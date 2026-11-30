import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// What the transport is doing, for the overlay to show and for tests to assert.
public enum TransportState: Equatable {
    case idle
    case connecting
    /// Socket open, `hello` sent, waiting for `paired`.
    case handshaking
    case paired
    /// Dropped and waiting to retry. `attempt` counts from 0.
    case reconnecting(attempt: Int)
    /// Refused for a reason that retrying will not fix — a version mismatch, a rejected token.
    /// The tester is told; the SDK stops trying.
    case refused(reason: String)
}

/// Reports the upgrade completing. Separate from the transport so the session — which retains its
/// delegate until invalidated — does not retain the transport with it.
private final class SocketDelegate: NSObject, URLSessionWebSocketDelegate {

    private weak var transport: WebSocketTransport?

    init(transport: WebSocketTransport) {
        self.transport = transport
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        transport?.socketDidOpen(webSocketTask)
    }
}

/// The device → desktop WebSocket client (FR-025, FR-026, R3, R4, R18).
///
/// The desktop is the server; this is a client. Protocol v2 sends captured values verbatim.
/// Transport serialises the records it receives without masking or content inspection
/// (Principle I, TC-003).
///
/// ## Structure
///
/// The protocol decisions live in `ContractVersion`, `TransportFrame` and `TransportBacklog`,
/// which have no socket in them and are tested directly. This type is the part that cannot be
/// tested without a peer: it owns the socket, the state machine and the retry timer.
final class WebSocketTransport {

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.testlabsdk.transport", qos: .utility)
    /// Held while a frame is handed to the socket, and across **both** halves of a media pair, so
    /// no text frame can be handed over between a `media_chunk` and its bytes (ios-163). The
    /// desktop files a binary frame only against the text frame just before it, and any frame but
    /// telemetry in between made it discard the bytes. `task.send` returns at once, so this is
    /// held for microseconds, never for the network.
    private let sendLock = NSLock()
    /// Runs between a media pair's two sends, with `sendLock` held. A test uses it to try to slip
    /// a frame in from another thread.
    var betweenMediaHalvesForTesting: (() -> Void)?

    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var backlog: TransportBacklog
    private let policy: ReconnectPolicy
    private var attempt = 0
    /// How many automatic retries a drop gets before the transport stops (ios-176).
    private let maxRetries: Int
    /// The retries ran out: `.idle`, but the routes and credential are kept, so the network
    /// returning or the app coming to the foreground dials again (`redialIfWaiting`).
    private var retriesExhausted = false
    private var retryWorkItem: DispatchWorkItem?
    /// Bumped whenever a scheduled retry is superseded, so one that already started running when
    /// `redialIfWaiting` replaced it does not dial a second socket.
    private var retryGeneration = 0
    private var heartbeatTimer: DispatchSourceTimer?
    /// Ordered routes to the same desktop (`device-desktop-ws` 2.1.0), tried one at a time —
    /// never raced, because the pairing token is single-use.
    private var endpoints: [URL] = []
    private var endpointIndex = 0
    /// Whether the socket being dialed has actually completed its upgrade. Until it has, a
    /// failure means "this route is unusable", not "the connection dropped".
    private var socketOpen = false
    private var upgradeWorkItem: DispatchWorkItem?
    private var pairingToken: String?

    /// How long a route gets to complete its WebSocket upgrade before the next one is tried.
    /// Only applied while a further route exists; the last one has `lastRouteTimeout`.
    static let upgradeTimeout: TimeInterval = 2

    /// How long the **last** route gets to complete its upgrade before the attempt counts as
    /// failed (ios-135, Android `fc80076`'s watchdog on the final endpoint). Without it the
    /// dial waited on `URLSession`'s 60 s request timeout, so a tester pairing with a desktop that
    /// accepts the connection but never answers watched "Connecting…" for a minute. 10 s since
    /// ios-176, as Android's `04b3f1b` (it was 30).
    static let lastRouteTimeout: TimeInterval = 10

    /// Automatic retries after a drop before the transport stops and reads as disconnected
    /// (ios-176, Android `04b3f1b`'s `DEFAULT_MAX_RECONNECT_ATTEMPTS`). Retrying without end left
    /// the tester looking at "Reconnecting…" for a desktop that was gone. Stopping is not giving
    /// up: the network returning or the app coming to the foreground dials again from the start.
    static let maxAutomaticRetries = 3
    /// `lastRouteTimeout`, unless a test needs a shorter wait.
    private let lastRouteWait: TimeInterval

    /// How long the desktop gets to answer `hello` with `paired` or `nack` once the upgrade has
    /// completed (ios-174, Android `0560c3d`'s 10 s handshake watchdog). Without it a desktop that
    /// opened the socket and never answered left the device on "handshaking" for good: no frame
    /// is sent there, and no drop is ever reported, so the retry policy never took over.
    static let handshakeTimeout: TimeInterval = 10
    /// `handshakeTimeout`, unless a test needs a shorter wait.
    private let handshakeWait: TimeInterval
    private var handshakeWorkItem: DispatchWorkItem?

    private(set) var state: TransportState = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }

    var onStateChange: ((TransportState) -> Void)?

    /// A test case the desktop started. Delivered on the socket's receive queue — the overlay hops
    /// to main itself, as it already does for state changes.
    var onTestCasePush: ((PushedTestCase) -> Void)?

    /// A `command` the desktop sent (FR-027, FR-035a). Same delivery as above.
    var onCommand: ((DesktopCommand, _ bugId: UUID?, _ testCaseId: String?) -> Void)?

    /// The desktop's test plan runner (ios-128). Same delivery as above.
    var onRunnerState: ((RunnerState) -> Void)?
    /// The desktop's `media_chunk_ack` (ios-168). Called on the transport's receive queue.
    var onMediaChunkAck: ((_ captureId: UUID, _ offset: Int, _ totalSize: Int) -> Void)?
    /// The desktop renamed a session (ios-185). Called on the transport's receive queue.
    var onSessionMetadata: ((_ sessionId: UUID, _ name: String) -> Void)?
    /// The desktop filed a crash or a bug (ios-175). Called on the transport's receive queue.
    var onAck: ((_ crashId: UUID?, _ bugId: UUID?) -> Void)?

    /// The credential the desktop issued, for automatic reconnect without re-pairing
    /// (US2 scenario 7, FR-026). Persisted so it survives the relaunch a crash causes.
    static let credentialDefaultsKey = "com.testlabsdk.transport.reconnectCredential"
    var reconnectCredential: String? {
        get { UserDefaults.standard.string(forKey: Self.credentialDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.credentialDefaultsKey) }
    }

    /// Capabilities the **desktop** reported, so the overlay can show a feature as
    /// unsupported-by-this-desktop rather than hiding it (FR-050b).
    private(set) var peerCapabilities: [String] = []

    /// How often to send `heartbeat` while paired.
    static let heartbeatInterval: TimeInterval = 15

    /// What the desktop lists this device as (quickstart Scenario 2 step 2). Optional on the wire,
    /// but sending `null` forever means a bench of paired devices is identified only by UUID.
    ///
    /// **Not host-configurable**: `sdk-public-api.md` has no field for it, and adding one would be
    /// a contract change on both SDKs (the 2026-08-03 read-API Decision). Since iOS 16 this is the
    /// model name rather than the owner's chosen name unless the app is entitled — which is the
    /// better answer here anyway, and never a person's name (FR-055).
    static var deviceDisplayName: String? {
        #if canImport(UIKit)
        let name = UIDevice.current.name
        return name.isEmpty ? nil : name
        #else
        return nil
        #endif
    }

    init(
        backlog: TransportBacklog = TransportBacklog(),
        policy: ReconnectPolicy = ReconnectPolicy(),
        lastRouteTimeout: TimeInterval = WebSocketTransport.lastRouteTimeout,
        handshakeTimeout: TimeInterval = WebSocketTransport.handshakeTimeout,
        maxRetries: Int = WebSocketTransport.maxAutomaticRetries
    ) {
        self.backlog = backlog
        self.policy = policy
        self.maxRetries = maxRetries
        self.lastRouteWait = lastRouteTimeout
        self.handshakeWait = handshakeTimeout
    }

    // MARK: - Lifecycle

    /// - Parameter pairingToken: present only on first pairing. On a return visit the stored
    ///   reconnect credential is used instead — the contract accepts exactly one.
    func connect(to endpoint: URL, pairingToken: String? = nil) {
        connect(to: [endpoint], pairingToken: pairingToken)
    }

    /// - Parameter endpoints: ordered routes to one desktop. The first is dialed; a later one is
    ///   tried only if the one before it cannot complete its upgrade (2.1.0).
    func connect(to endpoints: [URL], pairingToken: String? = nil) {
        guard !endpoints.isEmpty else { return }
        lock.lock()
        // A new attempt replaces the old one entirely (ios-116). A retry or route timeout the old
        // attempt scheduled would otherwise fire later and dial again, a second socket spending
        // the new pairing token twice.
        retryWorkItem?.cancel()
        retryWorkItem = nil
        upgradeWorkItem?.cancel()
        upgradeWorkItem = nil
        handshakeWorkItem?.cancel()
        handshakeWorkItem = nil
        self.endpoints = endpoints
        self.endpointIndex = 0
        self.pairingToken = pairingToken
        attempt = 0
        retriesExhausted = false
        lock.unlock()
        openSocket()
    }

    func disconnect() {
        lock.lock()
        retryWorkItem?.cancel()
        retryWorkItem = nil
        upgradeWorkItem?.cancel()
        upgradeWorkItem = nil
        handshakeWorkItem?.cancel()
        handshakeWorkItem = nil
        stopHeartbeatLocked()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        endpoints = []
        endpointIndex = 0
        socketOpen = false
        retriesExhausted = false
        lock.unlock()
        state = .idle
    }

    var isPaired: Bool { state == .paired }

    /// Disconnected only because the retries ran out (ios-176): it will dial again on its own, so
    /// a frame sent now belongs in the backlog, as during `.reconnecting`.
    var isWaitingToRedial: Bool {
        lock.lock(); defer { lock.unlock() }
        return retriesExhausted
    }
    var backlogCount: Int {
        lock.lock(); defer { lock.unlock() }
        return backlog.count
    }

    // MARK: - Sending

    /// Queues a frame. While disconnected it goes to the bounded backlog (FR-026) rather than
    /// being dropped or blocking the caller.
    func send(_ frame: [String: Any]) {
        guard let json = TransportFrame.json(frame) else { return }
        send(json: json)
    }

    func send(json: String) {
        lock.lock()
        guard case .paired = state, let task = task else {
            backlog.append(json)
            lock.unlock()
            return
        }
        lock.unlock()

        sendLock.lock()
        defer { sendLock.unlock() }
        task.send(.string(json)) { [weak self] error in
            guard let self = self, error != nil else { return }
            // A send that failed never reached the desktop, so it belongs in the backlog rather
            // than being lost — the drop is about to be detected anyway.
            self.lock.lock()
            self.backlog.append(json)
            self.lock.unlock()
            self.handleDrop()
        }
    }

    /// A JSON control frame immediately followed by its binary payload (FR-044, R16).
    ///
    /// **Never backlogged.** The backlog is a bounded rolling buffer of *records* (2 000 frames);
    /// letting a multi-megabyte capture into it would evict a session's worth of log frames to
    /// carry bytes the desktop is not waiting on. A media transfer interrupted by a drop is
    /// resumed by `MediaTransfer` from its last offset instead — which is what R16 asks for.
    ///
    /// - Returns: whether the pair was handed to a live socket.
    ///
    /// - Parameter completion: `true` once both halves reached the socket; `false` if the pair
    ///   was never handed over or either half failed (ios-130). Never on the caller's thread.
    @discardableResult
    func sendMedia(
        control: [String: Any], payload: Data, completion: ((Bool) -> Void)? = nil
    ) -> Bool {
        lock.lock()
        guard case .paired = state, let task = task, let json = TransportFrame.json(control) else {
            lock.unlock()
            queue.async { completion?(false) }
            return false
        }
        lock.unlock()

        let controlSent = DispatchGroup()
        var controlOK = true
        controlSent.enter()
        sendLock.lock()
        defer { sendLock.unlock() }
        task.send(.string(json)) { error in
            controlOK = error == nil
            controlSent.leave()
        }
        betweenMediaHalvesForTesting?()
        task.send(.data(payload)) { [weak self] error in
            controlSent.notify(queue: self?.queue ?? .global()) {
                if error != nil { self?.handleDrop() }
                completion?(error == nil && controlOK)
            }
        }
        return true
    }

    // MARK: - Socket

    private func openSocket() {
        lock.lock()
        guard endpointIndex < endpoints.count else {
            lock.unlock()
            return
        }
        let endpoint = endpoints[endpointIndex]
        let hasFallback = endpointIndex + 1 < endpoints.count
        socketOpen = false
        // A session is created per attempt and holds the delegate; leaving the previous one
        // alive would retain a socket we have already abandoned.
        session?.invalidateAndCancel()
        let configuration = URLSessionConfiguration.ephemeral
        // The SDK's own traffic must never be captured by the SDK. `TrafficInterceptor` prepends
        // itself to `.default` and `.ephemeral` configurations (the 2026-08-03 swizzle Decision),
        // so the interceptor is removed here explicitly — otherwise every frame sent would
        // produce a log event describing itself, which would then be sent.
        configuration.protocolClasses = (configuration.protocolClasses ?? []).filter {
            $0 != TrafficInterceptor.self
        }
        let delegate = SocketDelegate(transport: self)
        let session = URLSession(
            configuration: configuration, delegate: delegate, delegateQueue: nil
        )
        let task = session.webSocketTask(with: endpoint)
        self.session = session
        self.task = task
        lock.unlock()

        state = .connecting
        task.resume()
        receiveNext()

        // `hello` waits for the upgrade rather than being written into the socket's buffer at
        // `resume`. The token is single-use: writing it towards a route that turns out to be
        // unreachable is what leaves a cross-network pairing stuck on "connecting" forever, and
        // it must not be spent before the desktop is known to be on the other end.
        //
        // The last route has no next one to move to, so its timeout is a drop: the retry policy
        // takes over, and a pairing attempt is told it could not reach the desktop (ios-116).
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if hasFallback {
                self.advanceEndpoint(after: task)
            } else {
                self.lastRouteTimedOut(task)
            }
        }
        lock.lock()
        upgradeWorkItem = work
        lock.unlock()
        queue.asyncAfter(
            deadline: .now() + (hasFallback ? Self.upgradeTimeout : lastRouteWait), execute: work
        )
    }

    /// The upgrade completed — this route works, so the handshake starts here.
    fileprivate func socketDidOpen(_ opened: URLSessionWebSocketTask) {
        lock.lock()
        guard opened === task else {
            lock.unlock()
            return
        }
        socketOpen = true
        upgradeWorkItem?.cancel()
        upgradeWorkItem = nil
        lock.unlock()
        sendHello()
    }

    /// Gives up on the route being dialed and moves to the next one.
    ///
    /// - Returns: `false` — leaving the caller's own drop handling to run — once the socket has
    ///   opened, when no route is left, or when the report came from an abandoned attempt.
    @discardableResult
    private func advanceEndpoint(after failed: URLSessionWebSocketTask?) -> Bool {
        lock.lock()
        guard failed === task, !socketOpen, endpointIndex + 1 < endpoints.count else {
            lock.unlock()
            return false
        }
        upgradeWorkItem?.cancel()
        upgradeWorkItem = nil
        endpointIndex += 1
        task?.cancel(with: .abnormalClosure, reason: nil)
        task = nil
        lock.unlock()
        openSocket()
        return true
    }

    /// Only for the socket still being dialed: one that opened, or was replaced, is left alone.
    private func lastRouteTimedOut(_ dialed: URLSessionWebSocketTask) {
        lock.lock()
        let stillDialing = dialed === task && !socketOpen
        lock.unlock()
        guard stillDialing else { return }
        handleDrop(from: dialed)
    }

    private func sendHello() {
        let frame = TransportFrame.hello(
            deviceId: TestlabSDKCore.shared.deviceId,
            osVersion: CrashCapture.osVersion,
            displayName: WebSocketTransport.deviceDisplayName,
            pairingToken: pairingToken,
            reconnectCredential: pairingToken == nil ? reconnectCredential : nil
        )
        guard let json = TransportFrame.json(frame) else { return }

        state = .handshaking
        lock.lock()
        let task = self.task
        guard let dialed = task else {
            lock.unlock()
            return
        }
        let watchdog = DispatchWorkItem { [weak self] in self?.handshakeTimedOut(dialed) }
        handshakeWorkItem?.cancel()
        handshakeWorkItem = watchdog
        lock.unlock()
        queue.asyncAfter(deadline: .now() + handshakeWait, execute: watchdog)

        dialed.send(.string(json)) { [weak self] error in
            if error != nil { self?.handleDrop() }
        }
    }

    /// The desktop opened the socket and has not answered `hello`. Counted as a drop, so the
    /// retry policy dials again; a socket that paired, was refused or was replaced is left alone.
    private func handshakeTimedOut(_ dialed: URLSessionWebSocketTask) {
        lock.lock()
        let stillWaiting = dialed === task && state == .handshaking
        handshakeWorkItem = nil
        lock.unlock()
        guard stillWaiting else { return }
        handleDrop(from: dialed)
    }

    private func receiveNext() {
        lock.lock()
        let task = self.task
        lock.unlock()

        task?.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message {
                    self.handle(InboundFrame.parse(text))
                }
                // Binary frames are not expected from the desktop in this contract; ignored
                // rather than treated as an error (FR-000d).
                self.receiveNext()
            case .failure:
                self.handleDrop(from: task)
            }
        }
    }

    private func handle(_ frame: InboundFrame) {
        switch frame {
        case .paired(let credential, let contractVersion, let capabilities):
            switch ContractVersion.negotiate(peer: contractVersion) {
            case .refuse(let reason):
                // No partial connection (FR-000c). Close and stop — retrying cannot fix a
                // version mismatch, and a client that kept trying would hammer the desktop.
                refuse(reason: reason)
            case .compatible:
                if let credential = credential { reconnectCredential = credential }
                peerCapabilities = capabilities
                lock.lock()
                // Spent. A reconnect presents the credential instead — re-sending a consumed
                // single-use token would be nacked as expired.
                pairingToken = nil
                attempt = 0
                handshakeWorkItem?.cancel()
                handshakeWorkItem = nil
                let queued = backlog.drain()
                lock.unlock()
                state = .paired
                startHeartbeat()
                // Flushed in recorded order: the contract emits a `user_action` before the
                // records it causes, and reordering would misgroup them on the desktop.
                queued.forEach(send(json:))
            }

        case .nack(let reason):
            // `malformed` once paired is about one frame the desktop could not file, not about this
            // device (Android `5bfadf4`). Refusing would close the socket and, since a refused
            // transport never retries, leave the device offline until someone scans again.
            if state == .paired, reason == "malformed" { return }
            refuse(reason: WebSocketTransport.message(forNack: reason))

        case .testCasePush(let testCase):
            // Handed on rather than answered here: only a person can accept a test case (FR-012a),
            // and this type owns the socket, not the decision.
            onTestCasePush?(testCase)

        case .command(let command, let bugId, let testCaseId):
            // Handed on for the same reason: pausing capture, clearing buffers and taking a
            // screenshot are the core's business. This type reads frames and owns the socket.
            onCommand?(command, bugId, testCaseId)

        case .runnerState(let runner):
            onRunnerState?(runner)

        case .mediaChunkAck(let captureId, let offset, let totalSize):
            onMediaChunkAck?(captureId, offset, totalSize)

        case .sessionMetadata(let sessionId, let name):
            onSessionMetadata?(sessionId, name)

        case .ack(let crashId, let bugId):
            if crashId != nil || bugId != nil { onAck?(crashId, bugId) }

        case .ignored:
            // Unknown and unhandled types are ignored silently, never errors (FR-000d). This is
            // what lets a newer desktop talk to an older SDK.
            break
        }
    }

    /// A `nack` reason turned into something a tester can act on.
    static func message(forNack reason: String) -> String {
        switch reason {
        case "expired_token":
            return "The pairing code has expired or was already used. Get a fresh one from the desktop."
        case "not_allowlisted":
            return "This device is not registered on the desktop. Add it there, then pair again."
        case "disabled":
            return "This device is registered but disabled on the desktop."
        case "version_mismatch":
            return "The desktop refused this SDK's protocol version. One of the two is out of date."
        case "malformed":
            return "The desktop could not read this SDK's handshake."
        default:
            return "The desktop refused the connection (\(reason))."
        }
    }

    private func refuse(reason: String) {
        lock.lock()
        retryWorkItem?.cancel()
        retryWorkItem = nil
        upgradeWorkItem?.cancel()
        upgradeWorkItem = nil
        handshakeWorkItem?.cancel()
        handshakeWorkItem = nil
        stopHeartbeatLocked()
        task?.cancel(with: .policyViolation, reason: Data(reason.utf8))
        task = nil
        lock.unlock()
        state = .refused(reason: reason)
    }

    private func handleDrop(from failed: URLSessionWebSocketTask? = nil) {
        // A pre-upgrade failure means this route is unusable, not that the desktop is gone.
        if advanceEndpoint(after: failed) { return }

        lock.lock()
        // Already refused, already retrying, or deliberately disconnected — nothing to do.
        if case .refused = state { lock.unlock(); return }
        if endpoints.isEmpty { lock.unlock(); return }
        if retryWorkItem != nil { lock.unlock(); return }
        if let failed = failed, failed !== task { lock.unlock(); return }

        upgradeWorkItem?.cancel()
        upgradeWorkItem = nil
        handshakeWorkItem?.cancel()
        handshakeWorkItem = nil
        socketOpen = false
        // A retry starts at the LAN route again: it is the preferred one, and a Quick Tunnel URL
        // is ephemeral anyway.
        endpointIndex = 0
        stopHeartbeatLocked()
        task?.cancel(with: .abnormalClosure, reason: nil)
        task = nil

        // Out of retries: stop and read as disconnected, routes kept for `redialIfWaiting`.
        if attempt >= maxRetries {
            retriesExhausted = true
            lock.unlock()
            state = .idle
            return
        }

        let thisAttempt = attempt
        attempt += 1
        let delay = policy.jittered(for: thisAttempt)
        retryGeneration += 1
        let generation = retryGeneration

        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            guard generation == self.retryGeneration, self.retryWorkItem != nil else {
                self.lock.unlock()
                return
            }
            self.retryWorkItem = nil
            self.lock.unlock()
            self.openSocket()
        }
        retryWorkItem = work
        lock.unlock()

        state = .reconnecting(attempt: thisAttempt)
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Dials now instead of waiting out the backoff, from the first route, when a retry is pending
    /// (ios-157, Android `5bfadf4`), or when the retries ran out (ios-176, Android's
    /// `reconnectNow`). Called when the network returns and when the app comes to the foreground.
    /// Paired, mid-dial, refused and disconnected by the tester are all left alone.
    func redialIfWaiting() {
        lock.lock()
        if retriesExhausted, state == .idle, !endpoints.isEmpty {
            retriesExhausted = false
        } else if case .reconnecting = state, let pending = retryWorkItem {
            pending.cancel()
            retryWorkItem = nil
            retryGeneration += 1
        } else {
            lock.unlock()
            return
        }
        endpointIndex = 0
        attempt = 0
        lock.unlock()
        openSocket()
    }

    // MARK: - Heartbeat

    private func startHeartbeat() {
        lock.lock()
        stopHeartbeatLocked()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + Self.heartbeatInterval, repeating: Self.heartbeatInterval
        )
        timer.setEventHandler { [weak self] in
            self?.send(TransportFrame.heartbeat())
        }
        heartbeatTimer = timer
        lock.unlock()
        timer.resume()
    }

    /// Caller must hold `lock`.
    private func stopHeartbeatLocked() {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
    }

    // MARK: - Test seams

    func handleFrameForTesting(_ frame: InboundFrame) { handle(frame) }
    func setStateForTesting(_ state: TransportState) { self.state = state }
    func enqueueForTesting(_ json: String) {
        lock.lock(); backlog.append(json); lock.unlock()
    }
    var backlogFramesForTesting: [String] {
        lock.lock(); defer { lock.unlock() }
        return backlog.frames
    }
}

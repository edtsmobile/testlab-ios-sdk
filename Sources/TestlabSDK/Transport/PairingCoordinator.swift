import Foundation

/// Owns the one transport, and is what turns a scanned pairing code into a live connection
/// (FR-016, FR-020, FR-026).
///
/// This is where ios-013's transport stops being wired to nothing: `pair(with:)` supplies the
/// endpoint and token it has been waiting for, and the capture ingress starts streaming through
/// it.
final class PairingCoordinator: CaptureStreamSink, MediaTransferPeer {

    static let shared = PairingCoordinator()

    private let lock = NSLock()
    private var transport: WebSocketTransport?
    private var redialTriggers: RedialTriggers?

    /// The desktop this device last paired with, so a return visit needs no QR at all — the
    /// reconnect credential alone is enough (US2 scenario 7, FR-026).
    static let endpointDefaultsKey = "com.testlabsdk.transport.lastEndpoint"
    var lastEndpoint: URL? {
        get { UserDefaults.standard.url(forKey: Self.endpointDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.endpointDefaultsKey) }
    }

    /// Every route the last QR gave, LAN first (2.1.0), so a reconnect dials what the scan did
    /// (ios-157, Android `5bfadf4`). With the LAN address alone, a device that paired through the
    /// desktop's tunnel, or whose desktop is on another network now, retried a dead route forever.
    static let routesDefaultsKey = "com.testlabsdk.transport.lastRoutes"
    var lastRoutes: [URL] {
        get {
            (UserDefaults.standard.stringArray(forKey: Self.routesDefaultsKey) ?? [])
                .compactMap(URL.init(string:))
        }
        set {
            UserDefaults.standard.set(
                newValue.isEmpty ? nil : newValue.map(\.absoluteString),
                forKey: Self.routesDefaultsKey
            )
        }
    }

    /// What a reconnect dials: the stored routes, or the LAN address alone for a pairing made
    /// before the routes were kept.
    var reconnectRoutes: [URL] {
        let routes = lastRoutes
        if !routes.isEmpty { return routes }
        return lastEndpoint.map { [$0] } ?? []
    }

    var onStateChange: ((TransportState) -> Void)?

    private(set) var state: TransportState = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }

    private init() {}

    // MARK: - Pairing

    @discardableResult
    func pair(with payload: PairingPayload) -> TransportState {
        let transport = makeTransport()
        // The LAN entry first, then the tunnel. A Quick Tunnel URL is ephemeral, so a reconnect
        // after the desktop restarts its connector reaches it over the LAN or needs a fresh QR.
        lastEndpoint = payload.endpoint
        lastRoutes = payload.endpoints
        transport.connect(to: payload.endpoints, pairingToken: payload.token)
        return state
    }

    /// Reconnects to the last desktop using the stored credential — no token, no QR. Every route
    /// its QR gave is tried in order, as the scan did (ios-157).
    ///
    /// - Returns: `false` when this device has never paired, so the caller can send the tester to
    ///   the scanner instead of silently doing nothing.
    @discardableResult
    func reconnectToLastDesktop() -> Bool {
        let routes = reconnectRoutes
        guard !routes.isEmpty else { return false }
        let transport = makeTransport()
        guard transport.reconnectCredential != nil else { return false }
        transport.connect(to: routes, pairingToken: nil)
        return true
    }

    /// Dials now instead of waiting out the backoff: the network came back, or the app returned
    /// to the foreground (Android `5bfadf4`'s `ensureConnected`). Only a connection that is
    /// waiting to retry is touched; paired, mid-dial, refused or disconnected are left alone.
    func redialIfWaiting() {
        lock.lock()
        let transport = self.transport
        lock.unlock()
        transport?.redialIfWaiting()
    }

    /// Starts watching for the two moments a waiting connection should retry at once. Idempotent.
    func startRedialTriggers() {
        lock.lock()
        defer { lock.unlock() }
        guard redialTriggers == nil else { return }
        redialTriggers = RedialTriggers { [weak self] in self?.redialIfWaiting() }
    }

    func disconnect() {
        lock.lock()
        let transport = self.transport
        lock.unlock()
        transport?.disconnect()
        state = .idle
        // Directly, not by waiting for a state change: with no transport there is no state change
        // to observe, and "disconnect" is the tester ending the session either way.
        clearActiveTestCase()
        setRunnerState(.idle)
    }

    /// Forgets this desktop entirely — endpoint and credential. The tester must scan again.
    func unpair() {
        disconnect()
        lastEndpoint = nil
        lastRoutes = []
        makeTransport().reconnectCredential = nil
    }

    var isPaired: Bool {
        if case .paired = state { return true }
        return false
    }

    /// True when a reconnect is possible without scanning anything.
    var hasPairedBefore: Bool {
        !reconnectRoutes.isEmpty && makeTransport().reconnectCredential != nil
    }

    // MARK: - Media (FR-044, FR-044a)

    /// The bug-attached capture transfer. Lazy so the coordinator and it can hold each other
    /// without an initialisation order problem.
    private(set) lazy var media = MediaTransfer(peer: self)

    /// Queues an attached capture's binary for the desktop. Called from the attach path only —
    /// never from a capture path, because nothing leaves the device automatically (FR-048).
    func uploadAttachedCapture(_ captureId: UUID) {
        media.enqueue(captureId)
    }

    func sendMediaChunk(_ control: [String: Any], payload: Data, completion: @escaping (Bool) -> Void) {
        lock.lock()
        let transport = self.transport
        lock.unlock()
        guard let transport = transport else { return completion(false) }
        transport.sendMedia(control: control, payload: payload, completion: completion)
    }

    // MARK: - Test cases (FR-012a, FR-012b)

    /// Asks whoever can reach the tester. Set by the overlay; never answered here, because only a
    /// person can accept a test case.
    var onTestCasePush: ((PushedTestCase) -> Void)?

    /// The case the tester accepted, or `nil`. What the banner shows.
    private(set) var activeTestCase: PushedTestCase?
    var onActiveTestCaseChange: ((PushedTestCase?) -> Void)?

    /// A push that arrived before the overlay attached its handler. The overlay drains it when it
    /// loads — the same gap `onStateChange` has, handled the same way.
    private var pendingTestCase: PushedTestCase?

    private func receive(_ testCase: PushedTestCase) {
        // `headless` has no UI at all, so nobody can be asked. Declining says so immediately rather
        // than leaving the desktop waiting on a device that can never answer — and it is the only
        // safe direction: accepting on the tester's behalf is exactly what FR-012a's "explicit"
        // forbids.
        guard TestlabSDKCore.shared.activeConfig?.mode == .overlay else {
            respond(to: testCase, accepted: false)
            return
        }
        if let handler = onTestCasePush {
            handler(testCase)
        } else {
            pendingTestCase = testCase
        }
    }

    /// Handed to the overlay when it attaches, and cleared — a push is answered once.
    func takePendingTestCase() -> PushedTestCase? {
        defer { pendingTestCase = nil }
        return pendingTestCase
    }

    /// Reports the tester's answer. **Both** answers are sent: a decline that stayed on the device
    /// is indistinguishable from a push that never arrived.
    func respond(to testCase: PushedTestCase, accepted: Bool) {
        // A decline must not start capture against the case (FR-012a) — which here means it never
        // becomes active, so nothing shows it as running and no frame claims it.
        activeTestCase = accepted ? testCase : nil
        send(TransportFrame.testCaseResponse(testCaseId: testCase.testCaseId, accepted: accepted))
        onActiveTestCaseChange?(activeTestCase)
    }

    /// Clears the running case. The contract has **no** "case finished" frame, so this is driven by
    /// the connection ending: the desktop that owns the case is gone, and a banner still naming it
    /// would be claiming a run that nothing is recording.
    private func clearActiveTestCase() {
        guard activeTestCase != nil else { return }
        activeTestCase = nil
        pendingTestCase = nil
        onActiveTestCaseChange?(nil)
    }

    // MARK: - Test plan runner (ios-128)

    /// The desktop's runner, as it last said. Main thread only.
    ///
    /// **Only while paired.** The desktop pushes it on pairing if a run is active, and not at all
    /// if none is, so a state kept across a drop could name a run that stopped meanwhile. It is
    /// cleared the moment the connection leaves `.paired` and filled again by the next push.
    private(set) var runnerState: RunnerState = .idle
    var onRunnerStateChange: ((RunnerState) -> Void)?

    /// Main thread. A push that lands after the connection ended is stale and dropped.
    func receiveRunnerState(_ runner: RunnerState) {
        setRunnerState(isPaired ? runner : .idle)
    }

    private func setRunnerState(_ runner: RunnerState) {
        guard runner != runnerState else { return }
        runnerState = runner
        onRunnerStateChange?(runner)
    }

    // MARK: - Streaming (CaptureStreamSink)
    //
    // `CaptureIngress` hands through the same full-fidelity value it buffered (TC-003).

    func stream(_ event: APILogEvent) {
        send(TransportFrame.logEvent(event))
    }

    func stream(_ event: AppLogEvent) {
        send(TransportFrame.appLog(event))
    }

    func stream(_ action: UserAction) {
        send(TransportFrame.userAction(action))
    }

    /// Crash reports go on the **next pairing**, not at crash time — by then the process is gone,
    /// and the launch that follows a crash is normally not paired yet. So the flush is driven by
    /// the transport reaching `.paired`, never by the crash itself.
    ///
    /// Sent oldest first, matching the order the desktop lists them in, and each is sent **once**:
    /// crash history is durable (FR-035c) and would otherwise be re-sent in full on every
    /// reconnect, turning one crash into a report per reconnection.
    ///
    /// **Sent is not delivered** (ios-175, Android `0560c3d`): a crash enters the ledger only when
    /// the desktop answers `ack` with its `crash_id`. Until then it is in flight for this
    /// connection, and a drop puts it back in line for the next pairing. It used to count as sent
    /// the moment it was queued, so a drop between queueing and delivery lost it for good.
    func streamPendingCrashes(from store: DeviceStore) {
        let reports = store.crashes.all
        // Pruned to what history holds: history is capped at `CrashHistory.maxReports`, so a set
        // that only ever grew would end up naming crashes that no longer exist.
        let held = Set(reports.map { $0.crashId.uuidString })
        streamedCrashIds = streamedCrashIds.filter { held.contains($0) }
        for report in reports.reversed() where !hasStreamedCrash(report.crashId) {
            lock.lock(); inFlightCrashIds.insert(report.crashId); lock.unlock()
            if !send(TransportFrame.crashReport(report)) {
                lock.lock(); inFlightCrashIds.remove(report.crashId); lock.unlock()
            }
        }
    }

    static let streamedCrashIdsDefaultsKey = "com.testlabsdk.transport.streamedCrashIds"
    private var streamedCrashIds: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.streamedCrashIdsDefaultsKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.streamedCrashIdsDefaultsKey) }
    }

    /// Whether this crash has already left the device — the crash report screen's sync status
    /// reads this directly rather than duplicating the ledger.
    func hasStreamedCrash(_ crashId: UUID) -> Bool {
        lock.lock()
        let inFlight = inFlightCrashIds.contains(crashId)
        lock.unlock()
        return inFlight || streamedCrashIds.contains(crashId.uuidString)
    }

    /// Whether the desktop has filed this crash: its `ack` arrived (ios-175).
    func isCrashAcked(_ crashId: UUID) -> Bool {
        streamedCrashIds.contains(crashId.uuidString)
    }

    /// The crash report screen's manual "Sync to Desktop" action — everything else about crash
    /// delivery is automatic (`streamPendingCrashes`, above), but a tester who wants to *see* one
    /// specific crash confirmed delivered, or force a retry, has this instead of waiting for the
    /// next reconnect. Same ledger, same one-send guarantee: a crash `streamPendingCrashes` has
    /// not reached yet (say, sync was tapped mid-handshake) is not sent twice once it does.
    ///
    /// - Returns: whether the frame was actually handed to the transport — `false` only when the
    ///   device has never paired at all (`send`'s own guard), which the button being disabled in
    ///   `.offline` should already prevent.
    @discardableResult
    func syncCrash(_ report: CrashReport) -> Bool {
        guard !hasStreamedCrash(report.crashId) else { return true }
        lock.lock(); inFlightCrashIds.insert(report.crashId); lock.unlock()
        guard send(TransportFrame.crashReport(report)) else {
            lock.lock(); inFlightCrashIds.remove(report.crashId); lock.unlock()
            return false
        }
        return true
    }

    /// Streams a filed bug (ios-075). Returns whether it reached the wire — the caller stamps
    /// `syncedAt` only on `true`, so an unpaired submission stays in `unsynced` and goes out on
    /// the next connection, which is the shape `syncCrash` established at ios-037.
    ///
    /// Since ios-175 `true` means sent, not filed: the report is stamped synced when the desktop's
    /// `ack` names it (`receiveAck`), and an unacked one goes again on the next pairing.
    @discardableResult
    func syncBug(_ report: BugReport) -> Bool {
        lock.lock(); sentBugIds.insert(report.bugId); lock.unlock()
        let sent = send(TransportFrame.bugReport(report))
        if !sent { lock.lock(); sentBugIds.remove(report.bugId); lock.unlock() }
        return sent
    }

    /// Whether this bug went out on the current connection and waits for its ack.
    func isAwaitingAck(bugId: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return sentBugIds.contains(bugId)
    }

    // MARK: - Delivery on ack (ios-175, ios-164, Android `0560c3d`)

    /// How long a re-sent bug waits for its ack before the next one goes: Android's
    /// `bugSyncAckTimeoutMs`.
    static let bugAckTimeout: TimeInterval = 10
    /// `bugAckTimeout`, unless a test needs a shorter wait.
    var bugAckWait: TimeInterval = PairingCoordinator.bugAckTimeout
    private let deliveryQueue = DispatchQueue(label: "com.testlabsdk.transport.delivery")
    private var inFlightCrashIds: Set<UUID> = []
    private var sentBugIds: Set<UUID> = []
    private var bugAckWaiters: [UUID: DispatchSemaphore] = [:]

    private func receiveAck(crashId: UUID?, bugId: UUID?) {
        if let crashId = crashId {
            lock.lock(); inFlightCrashIds.remove(crashId); lock.unlock()
            if !streamedCrashIds.contains(crashId.uuidString) {
                streamedCrashIds += [crashId.uuidString]
            }
        }
        if let bugId = bugId {
            TestlabSDKCore.shared.deviceStore?.bugs.markSynced(bugId: bugId)
            lock.lock()
            sentBugIds.remove(bugId)
            let waiter = bugAckWaiters.removeValue(forKey: bugId)
            lock.unlock()
            waiter?.signal()
        }
    }

    /// A drop ends every wait: what was in flight goes again on the next pairing.
    private func dropAckWaits() {
        lock.lock()
        inFlightCrashIds.removeAll()
        sentBugIds.removeAll()
        let waiters = bugAckWaiters.values
        bugAckWaiters.removeAll()
        lock.unlock()
        waiters.forEach { $0.signal() }
    }

    /// Every unsynced bug, oldest first, each waiting up to `bugAckWait` for its ack; then the
    /// unconfirmed evidence, less any whose bug was not acked. On its own queue: the waits must
    /// not hold the socket's receive queue, which is where the acks arrive.
    private func deliverBugsThenMedia() {
        deliveryQueue.async { [weak self] in
            guard let self = self, let store = TestlabSDKCore.shared.deviceStore else { return }
            var unacked: Set<UUID> = []
            for bug in store.bugs.unsynced {
                guard self.isPaired else { return }
                if self.isAwaitingAck(bugId: bug.bugId) {
                    // Filed this connection and already on the wire: its ack is coming.
                    unacked.insert(bug.bugId)
                    continue
                }
                let waiter = DispatchSemaphore(value: 0)
                self.lock.lock(); self.bugAckWaiters[bug.bugId] = waiter; self.lock.unlock()
                let sent = self.syncBug(bug)
                let acked = sent && waiter.wait(timeout: .now() + self.bugAckWait) == .success
                    && store.bugs.report(withId: bug.bugId)?.syncedAt != nil
                self.lock.lock(); self.bugAckWaiters.removeValue(forKey: bug.bugId); self.lock.unlock()
                if !acked { unacked.insert(bug.bugId) }
            }
            guard self.isPaired else { return }
            self.media.enqueueUnconfirmed(from: store.captures.all.filter { capture in
                capture.bugId.map { !unacked.contains($0) } ?? true
            })
            self.media.resume()
        }
    }

    // MARK: - Session names (ios-185, contract 2.3.0, Android `bf8bc48`)

    /// The overlay's hook for a rename the desktop made, so a list or chip on screen can redraw.
    /// Called on main.
    var onSessionRenamed: ((UUID) -> Void)?

    /// The tester renamed a session. Unpaired it is not queued: every named session goes again
    /// on `paired` (`streamSessionNames`), as Android's `flushSessionMetadata`.
    @discardableResult
    func syncSessionName(sessionId: UUID, name: String) -> Bool {
        isPaired && send(TransportFrame.sessionMetadata(sessionId: sessionId, name: name))
    }

    /// Every session whose name is the tester's rather than the default, as Android sends every
    /// session it has a name row for.
    private func streamSessionNames(from store: DeviceStore) {
        for session in store.sessions.all
        where session.name != RecordedSession.defaultName(for: session.startedAt) {
            send(TransportFrame.sessionMetadata(sessionId: session.sessionId, name: session.name))
        }
    }

    /// The desktop's operator renamed a session. Not echoed back: the desktop already has it.
    private func receiveSessionName(sessionId: UUID, name: String) {
        guard TestlabSDKCore.shared.deviceStore?.sessions.rename(sessionId, to: name) == true else { return }
        DispatchQueue.main.async { self.onSessionRenamed?(sessionId) }
    }

    @discardableResult
    private func send(_ frame: [String: Any]) -> Bool {
        lock.lock()
        let transport = self.transport
        lock.unlock()
        // Unpaired, the frame is simply not sent. It is **not** queued: the backlog exists for a
        // dropped connection (FR-026), and filling it while the tester has never paired at all
        // would flush a session's worth of stale records at whoever they eventually connect to.
        // A transport that ran out of retries (ios-176) still queues: it dials again on its own.
        guard let transport = transport, transport.state != .idle || transport.isWaitingToRedial
        else { return false }
        transport.send(frame)
        return true
    }

    // MARK: - Transport

    @discardableResult
    private func makeTransport() -> WebSocketTransport {
        lock.lock()
        if let existing = transport {
            lock.unlock()
            return existing
        }
        let created = WebSocketTransport()
        created.onTestCasePush = { [weak self] testCase in
            DispatchQueue.main.async { self?.receive(testCase) }
        }
        // Straight to the core, on main: `clear_log` reaches the overlay's data and
        // `request_screenshot` renders host windows, neither of which is safe off it.
        created.onCommand = { command, bugId, testCaseId in
            DispatchQueue.main.async {
                TestlabSDKCore.shared.perform(command, bugId: bugId, testCaseId: testCaseId)
            }
        }
        created.onRunnerState = { [weak self] runner in
            DispatchQueue.main.async { self?.receiveRunnerState(runner) }
        }
        created.onMediaChunkAck = { [weak self] captureId, offset, totalSize in
            self?.media.recordAck(captureId: captureId, offset: offset, totalSize: totalSize)
        }
        created.onAck = { [weak self] crashId, bugId in
            self?.receiveAck(crashId: crashId, bugId: bugId)
        }
        created.onSessionMetadata = { [weak self] sessionId, name in
            self?.receiveSessionName(sessionId: sessionId, name: name)
        }
        created.onStateChange = { [weak self] state in
            guard let self = self else { return }
            self.state = state
            if state != .paired { self.dropAckWaits() }
            if state != .paired {
                // On main, behind any push already queued there, so it cannot be overtaken.
                DispatchQueue.main.async { self.setRunnerState(.idle) }
            }
            switch state {
            case .paired:
                // The one moment crash history can leave the device. Driven from the state change
                // rather than from `pair`/`reconnect` so a *dropped* connection coming back also
                // flushes anything recorded meanwhile.
                if let store = TestlabSDKCore.shared.deviceStore {
                    self.streamPendingCrashes(from: store)
                    self.streamSessionNames(from: store)
                }
                // Anything attached while there was no desktop to send it to (FR-044a), plus a
                // transfer a drop interrupted — resumed from its offset, not restarted (R16).
                // Every attached capture the desktop has not confirmed goes again, including those
                // from an earlier launch, whose queue lived only in memory (ios-168, Android
                // `uploadAllPending`).
                //
                // After the bugs they belong to (ios-164, ios-175, Android
                // `flushPendingBugReportsAndMedia`): every unsynced bug goes first and gets its ack,
                // and a bug's evidence waits for the next pairing if its bug was not acked.
                self.deliverBugsThenMedia()
            case .idle, .refused:
                // The desktop that owns the case is gone for good. **Not** `.reconnecting`: a drop
                // is expected to recover with the backlog intact (FR-026), and dropping the banner
                // on a blip would report the case as over while it is still running.
                DispatchQueue.main.async { self.clearActiveTestCase() }
            case .connecting, .handshaking, .reconnecting:
                break
            }
        }
        transport = created
        lock.unlock()
        return created
    }

    // MARK: - Test seams

    func resetForTesting() {
        disconnect()
        lock.lock()
        transport = nil
        lock.unlock()
        state = .idle
        activeTestCase = nil
        pendingTestCase = nil
        onTestCasePush = nil
        onActiveTestCaseChange = nil
        runnerState = .idle
        onRunnerStateChange = nil
        onSessionRenamed = nil
        // A transfer runs on its own queue and reads the device store. Left running across a reset
        // it would go on sending for a store the next test has already replaced.
        media.resetForTesting()
        UserDefaults.standard.removeObject(forKey: Self.endpointDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.routesDefaultsKey)
        UserDefaults.standard.removeObject(forKey: WebSocketTransport.credentialDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.streamedCrashIdsDefaultsKey)
        dropAckWaits()
        bugAckWait = Self.bugAckTimeout
    }

    /// Sets the runner as a push would, without the paired check: a test's overlay has no socket.
    func setRunnerStateForTesting(_ runner: RunnerState) { setRunnerState(runner) }

    /// Drives a push the way the socket does, for tests with no desktop in reach.
    func receiveForTesting(_ testCase: PushedTestCase) { receive(testCase) }

    var transportForTesting: WebSocketTransport? {
        lock.lock(); defer { lock.unlock() }
        return transport
    }
}

#if canImport(UIKit) && canImport(AVFoundation)
import UIKit

/// Where a manual recording's frames come from: the dashcam's ReplayKit capture in the app, a
/// test's own feeder in the suite.
protocol ManualFrameSource: AnyObject {
    /// The queue frames arrive on. The manual ring is only ever touched there.
    var frameQueue: DispatchQueue { get }
    /// Why frames cannot come, in the tester's words, or `nil` when they are coming.
    var unavailableReason: String? { get }
    func setManualRing(_ ring: DashcamRing?)
}

/// A recording the tester starts and stops from the overlay (ios-082, Android's
/// `startManualRecording` / `stopManualRecording`; FR-041, FR-045, FR-045a).
///
/// **The dashcam's capture, not a second one.** Android's manual frames are the same frames its
/// rolling recorder keeps, copied into a second list while recording. Here they go into a second
/// ring, on disk rather than in memory: five minutes at 10 fps is about 3,000 JPEGs, too many to
/// hold, and on disk a crash cannot lose them (FR-045).
///
/// **Still stretches are filled.** ReplayKit sends nothing while the screen does not change, and
/// the compiler places frames at a fixed rate. Every 1/fps with no new frame, the last one repeats
/// (a hard link), so a still minute plays as a minute.
///
/// **Interrupted is not lost (FR-045).** Stopped by the tester or the limit, it becomes a
/// recording. Cut short by leaving the app, it is saved then, marked partial. Cut short by a crash
/// or a kill, the frames are still on disk, and the next `start` saves them, marked partial.
final class ManualRecording {

    static let shared = ManualRecording()

    enum State: Equatable {
        case idle
        case recording(startedAt: Date)
        /// Stopped, compiling. A second stop or a new start waits for it.
        case stopping
    }

    enum StopReason: Equatable {
        /// The tester, from the overlay, or the host through `TestlabSDK.stopRecording`.
        case requested
        /// `config.recordingMaxDuration` reached (FR-045a).
        case limit
        /// The app went to the background (FR-045): kept, marked partial.
        case leftApp
    }

    /// Main thread, on every change of state. The overlay draws the FAB from it, so a recording
    /// the host starts through the API shows exactly as one the tester starts (ios-139).
    var onStateChange: ((State) -> Void)?
    /// Main thread, once a stopped recording is saved, or `nil` if it could not be.
    var onFinished: ((ScreenCapture?, StopReason) -> Void)?

    /// Written beside the frames at the start, so a recording recovered after a crash still
    /// carries its session, test case and screen.
    struct Meta: Codable {
        let sessionId: UUID?
        let testCaseId: String?
        let screenContext: String
        let startedAt: Date

        enum CodingKeys: String, CodingKey {
            case sessionId = "session_id"
            case testCaseId = "test_case_id"
            case screenContext = "screen_context"
            case startedAt = "started_at"
        }
    }

    static let metaName = "meta.json"
    /// Some headroom over the limit, so the last seconds before an auto-stop are never the ones
    /// the ring drops.
    static let headroomSeconds = 5

    private let lock = NSLock()
    private var _state: State = .idle
    var state: State {
        lock.lock(); defer { lock.unlock() }
        return _state
    }
    var isRecording: Bool {
        if case .recording = state { return true }
        return false
    }

    private var ring: DashcamRing?
    private var source: ManualFrameSource?
    private var filler: DispatchSourceTimer?
    private var meta: Meta?
    private var directory: URL?
    /// The limit and the leave-the-app stop live here, not in the overlay, so they hold for a
    /// recording the host started in `headless` mode too (ios-139).
    private var store: DeviceStore?
    private var maxDuration: TimeInterval = TestlabSDKConfig.defaultRecordingMaxDuration
    private var limitTimer: Timer?
    private var backgroundObserver: NSObjectProtocol?

    init() {}

    static func directory(base: URL) -> URL {
        base.appendingPathComponent("manual-recording", isDirectory: true)
    }

    /// How long the current recording has run, or `nil` when none is.
    func elapsed(now: Date = Date()) -> TimeInterval? {
        guard case .recording(let startedAt) = state else { return nil }
        return max(0, now.timeIntervalSince(startedAt))
    }

    /// Starts recording. Main thread.
    ///
    /// - Returns: why it could not start (FR-050b), or `nil` once it has.
    @discardableResult
    func start(
        store: DeviceStore, source: ManualFrameSource, maxDuration: TimeInterval,
        stamp: TestlabSDKCore.CaptureStamp, screenContext: String,
        fps: Int = Dashcam.fps, now: Date = Date()
    ) -> String? {
        guard state == .idle else {
            return state == .stopping ? "The last recording is still being saved." : nil
        }
        if let reason = source.unavailableReason { return reason }

        let fileManager = FileManager.default
        let directory = ManualRecording.directory(base: store.directory)
        try? fileManager.removeItem(at: directory)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let meta = Meta(
            sessionId: stamp.sessionId, testCaseId: stamp.testCaseId,
            screenContext: screenContext, startedAt: now
        )
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: directory.appendingPathComponent(ManualRecording.metaName))
        }
        let ring = DashcamRing(
            directory: directory,
            capacity: Int(max(1, maxDuration)) * fps + ManualRecording.headroomSeconds * fps
        )

        lock.lock()
        self.ring = ring
        self.source = source
        self.meta = meta
        self.directory = directory
        self.store = store
        self.maxDuration = maxDuration
        _state = .recording(startedAt: now)
        lock.unlock()

        source.setManualRing(ring)
        startFiller(ring: ring, on: source.frameQueue, fps: fps)
        limitTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkLimit()
        }
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self, self.isRecording, let store = self.store else { return }
            self.stop(store: store, reason: .leftApp)
        }
        onStateChange?(.recording(startedAt: now))
        return nil
    }

    /// FR-045a: at `maxDuration` it stops itself. Main thread; the timer calls it every 0.5 s.
    func checkLimit(now: Date = Date()) {
        guard let elapsed = elapsed(now: now), elapsed >= maxDuration, let store = store else { return }
        stop(store: store, reason: .limit, now: now)
    }

    private func startFiller(ring: DashcamRing, on queue: DispatchQueue, fps: Int) {
        let interval = 1.0 / Double(max(1, fps))
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler {
            // Only once there is a frame to repeat, and only after a real gap: a frame that is
            // merely late by a millisecond must not be doubled.
            guard let last = ring.lastWritten, Date().timeIntervalSince(last) >= interval * 1.5 else { return }
            ring.repeatLast()
        }
        lock.lock()
        filler = timer
        lock.unlock()
        timer.resume()
    }

    /// Stops and saves. Main thread; `completion` on main with the recording, or `nil` if there
    /// was nothing to save or the library refused it.
    ///
    /// - Parameter reason: why it stopped. Leaving the app keeps it marked partial (FR-045).
    func stop(store: DeviceStore, reason: StopReason = .requested, now: Date = Date(),
              completion: ((ScreenCapture?) -> Void)? = nil) {
        lock.lock()
        guard case .recording = _state, let source = source, let meta = meta, let directory = directory else {
            lock.unlock()
            DispatchQueue.main.async { completion?(nil) }
            return
        }
        _state = .stopping
        let filler = self.filler
        self.filler = nil
        lock.unlock()
        let partial = reason == .leftApp

        source.setManualRing(nil)
        filler?.cancel()
        stopWatching()
        onStateChange?(.stopping)
        // Behind any frame already on its way to the ring, then off both queues to compile.
        source.frameQueue.async {
            let frames = DashcamRing.frames(in: directory)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let capture = ManualRecording.save(
                    frames: frames, meta: meta, store: store, partial: partial, capturedAt: now
                )
                try? FileManager.default.removeItem(at: directory)
                DispatchQueue.main.async {
                    self?.finish()
                    completion?(capture)
                    self?.onStateChange?(.idle)
                    self?.onFinished?(capture, reason)
                }
            }
        }
    }

    private func finish() {
        lock.lock()
        _state = .idle
        ring = nil
        source = nil
        meta = nil
        directory = nil
        store = nil
        lock.unlock()
    }

    private func stopWatching() {
        limitTimer?.invalidate()
        limitTimer = nil
        if let observer = backgroundObserver {
            NotificationCenter.default.removeObserver(observer)
            backgroundObserver = nil
        }
    }

    /// Compiles the frames into a library recording (`source: .sdk`), stamped from `meta`.
    static func save(
        frames: [URL], meta: Meta, store: DeviceStore, partial: Bool, capturedAt: Date,
        fps: Int = Dashcam.fps
    ) -> ScreenCapture? {
        guard !frames.isEmpty else { return nil }
        let fileManager = FileManager.default
        let id = UUID()
        guard let destination = try? store.captures.files.prepareURL(forCaptureId: id, type: .recording),
              case .success(let durationMs) = DashcamCompiler.compile(frames: frames, fps: fps, to: destination)
        else { return nil }
        let size = ((try? fileManager.attributesOfItem(atPath: destination.path))?[.size] as? Int) ?? 0
        let capture = ScreenCapture(
            captureId: id, type: .recording, sessionId: meta.sessionId,
            desktopTestCaseId: meta.testCaseId, deviceId: TestlabSDKCore.shared.deviceId,
            screenContext: meta.screenContext, appBuild: CrashCapture.appBuild, capturedAt: capturedAt,
            durationMs: durationMs, byteSize: size, localPath: destination.path, isPartial: partial
        )
        do {
            try store.captures.add(capture)
            return capture
        } catch {
            // The library could not make room. The bytes have no record, so they go now.
            try? fileManager.removeItem(at: destination)
            return nil
        }
    }

    static func claimsDirectory(base: URL) -> URL {
        base.appendingPathComponent("manual-recording-claims", isDirectory: true)
    }

    /// Moves a recording a crash or a kill cut short (FR-045) out of the way, **synchronously**,
    /// at `start`: one rename, the dashcam's claim pattern. Compiling it takes a while, and a
    /// tester can start a new recording in the meantime, into the same directory. Compiled in
    /// place, the old one's clean-up deleted the new one's frames (found break-testing ios-082).
    static func claimInterrupted(store: DeviceStore) {
        let fileManager = FileManager.default
        let directory = ManualRecording.directory(base: store.directory)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        let claims = claimsDirectory(base: store.directory)
        try? fileManager.createDirectory(at: claims, withIntermediateDirectories: true)
        let destination = claims.appendingPathComponent(UUID().uuidString, isDirectory: true)
        if (try? fileManager.moveItem(at: directory, to: destination)) == nil {
            try? fileManager.removeItem(at: directory)
        }
    }

    /// Saves every claimed recording as a partial one. Off main; about a second per minute of
    /// video.
    @discardableResult
    static func recoverClaims(store: DeviceStore) -> [ScreenCapture] {
        let claims = claimsDirectory(base: store.directory)
        let pending = (try? FileManager.default.contentsOfDirectory(
            at: claims, includingPropertiesForKeys: nil
        )) ?? []
        return pending.compactMap { recover(claim: $0, store: store) }
    }

    /// Both steps at once, for a caller with nothing that could start a recording in between.
    @discardableResult
    static func recoverInterrupted(store: DeviceStore) -> ScreenCapture? {
        claimInterrupted(store: store)
        return recoverClaims(store: store).first
    }

    private static func recover(claim directory: URL, store: DeviceStore) -> ScreenCapture? {
        let fileManager = FileManager.default
        defer { try? fileManager.removeItem(at: directory) }
        let frames = DashcamRing.frames(in: directory)
        let meta = (try? Data(contentsOf: directory.appendingPathComponent(metaName)))
            .flatMap { try? JSONDecoder().decode(Meta.self, from: $0) }
            ?? Meta(sessionId: nil, testCaseId: nil, screenContext: "Recording", startedAt: Date())
        // When it ended: the last frame, the nearest thing to the moment it was cut short.
        let endedAt = frames.last
            .flatMap { (try? fileManager.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
            ?? meta.startedAt
        return save(frames: frames, meta: meta, store: store, partial: true, capturedAt: endedAt)
    }

    // MARK: - Test seams

    func resetForTesting() {
        lock.lock()
        filler?.cancel()
        filler = nil
        let source = self.source
        lock.unlock()
        source?.setManualRing(nil)
        stopWatching()
        finish()
        onStateChange = nil
        onFinished = nil
    }
}
#endif

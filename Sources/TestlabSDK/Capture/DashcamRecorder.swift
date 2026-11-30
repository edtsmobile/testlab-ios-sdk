#if canImport(UIKit) && canImport(ReplayKit)
import UIKit
import ReplayKit
import CoreImage

/// The crash dashcam's recording half (ios-060): the last `screenRecordingDuration` seconds, kept
/// on disk at all times, so a crash leaves them behind without doing any work.
///
/// **ReplayKit's in-process `startCapture`, the repo owner's choice** (EX-001, 2026-09-24):
/// - its buffers arrive off main, so the UI pays nothing. Measured on an iPhone 15 Pro Max: UI
///   frames p99 17.1 ms against a 16.7 ms baseline. Drawing the host instead cost about 20 ms of
///   main per frame (Findings 5 and 6);
/// - the overlay's window is not in its frames (Finding 4), which is FR-046 for video;
/// - the price is a permission prompt when capture starts. On by default, so it comes at
///   `TestlabSDK.start` (the owner's answer; Android's `enableScreenRecording` defaults to `true`).
///
/// Buffers come at about 60 a second. One in six is kept (10 fps, Android's rate), downscaled by
/// half, JPEG-encoded at 0.7 and appended to the ring, all on `queue`.
///
/// **Only on a device.** On a simulator ReplayKit reports success and delivers no frames
/// (Finding 3), so there the ring stays empty and nothing is claimed: no video, never a wrong one.
final class DashcamRecorder {

    static let shared = DashcamRecorder()

    enum State: Equatable {
        /// Not started, disabled by the host, or stopped.
        case off
        case starting
        case recording
        /// The tester said no to the prompt. Nothing is recorded this session; the crash screen
        /// says so where a video would be (FR-050b, ios-125).
        case declined
        case unavailable(String)
    }

    private let lock = NSLock()
    private var _state: State = .off
    var state: State {
        lock.lock(); defer { lock.unlock() }
        return _state
    }
    var onStateChange: ((State) -> Void)?

    private let queue = DispatchQueue(label: "com.testlabsdk.dashcam", qos: .utility)
    private let context = CIContext(options: [.useSoftwareRenderer: false])
    private var ring: DashcamRing?
    /// A manual recording's own ring while one runs (ios-082): every frame the dashcam keeps also
    /// lands here. Set and read under `lock`; written only on `queue`.
    private var manualRing: DashcamRing?
    private var fps = Dashcam.fps
    private var lastTaken: CFTimeInterval = 0
    private var inFlight = 0
    private var observers: [NSObjectProtocol] = []

    static let scale: CGFloat = 0.5
    static let jpegQuality: CGFloat = 0.7

    private init() {}

    /// Main thread: `TestlabSDK.start` calls it. The ring must already have been claimed or cleared.
    func start(ring: DashcamRing, fps: Int = Dashcam.fps) {
        lock.lock()
        guard _state == .off else { lock.unlock(); return }
        self.ring = ring
        self.fps = max(1, fps)
        lock.unlock()

        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable else {
            set(.unavailable("Screen capture is not available on this device."))
            return
        }
        // ReplayKit stops capture when the app leaves the foreground; pick it up again when it
        // comes back, so the ring covers the run the tester is actually in.
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.resumeIfNeeded() })
        begin()
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        let recorder = RPScreenRecorder.shared()
        if recorder.isRecording { recorder.stopCapture(handler: nil) }
        set(.off)
    }

    private func resumeIfNeeded() {
        guard state == .recording || state == .starting, !RPScreenRecorder.shared().isRecording else {
            return
        }
        begin()
    }

    private func begin() {
        set(.starting)
        RPScreenRecorder.shared().startCapture(handler: { [weak self] buffer, type, error in
            guard error == nil, type == .video else { return }
            self?.receive(buffer)
        }, completionHandler: { [weak self] error in
            guard let self = self else { return }
            guard let error = error else {
                self.set(.recording)
                return
            }
            let declined = (error as NSError).domain == RPRecordingErrorDomain
                && (error as NSError).code == RPRecordingErrorCode.userDeclined.rawValue
            self.set(declined ? .declined : .unavailable(error.localizedDescription))
        })
    }

    /// ReplayKit's queue. Throttle, then hand off; never blocks, never touches main.
    private func receive(_ buffer: CMSampleBuffer) {
        guard let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        let now = CACurrentMediaTime()
        lock.lock()
        // Backpressure: skip a frame while two are still encoding, as Android skips while the
        // previous one is compressing.
        guard now - lastTaken >= 1.0 / Double(fps), inFlight < 2, let ring = ring else {
            lock.unlock()
            return
        }
        lastTaken = now
        inFlight += 1
        lock.unlock()

        let image = CIImage(cvPixelBuffer: pixels)
            .transformed(by: CGAffineTransform(scaleX: DashcamRecorder.scale, y: DashcamRecorder.scale))
        queue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.lock.lock()
                self.inFlight -= 1
                self.lock.unlock()
            }
            guard let jpeg = self.context.jpegRepresentation(
                of: image, colorSpace: CGColorSpaceCreateDeviceRGB(),
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption:
                            DashcamRecorder.jpegQuality]
            ) else { return }
            ring.append(jpeg)
            self.lock.lock()
            let manual = self.manualRing
            self.lock.unlock()
            manual?.append(jpeg)
        }
    }

    private func set(_ state: State) {
        lock.lock()
        let changed = _state != state
        _state = state
        lock.unlock()
        if changed { onStateChange?(state) }
    }

    /// The ring being recorded into, and the queue it is written on, while recording: what
    /// "Report bug" clips from (ios-127). `nil` when not recording, so no clip is promised.
    var activeRing: (ring: DashcamRing, queue: DispatchQueue)? {
        lock.lock(); defer { lock.unlock() }
        guard _state == .recording, let ring = ring else { return nil }
        return (ring, queue)
    }

    // MARK: - Test seams

    func setStateForTesting(_ state: State) { set(state) }
}

// MARK: - Manual recording's frames (ios-082)

extension DashcamRecorder: ManualFrameSource {

    var frameQueue: DispatchQueue { queue }

    /// Why a manual recording cannot start, in the tester's words (FR-050b), or `nil` when frames
    /// are flowing. Recording rides on the dashcam's capture, so it needs that capture running.
    var unavailableReason: String? {
        switch state {
        case .recording:
            return nil
        case .starting:
            return "Screen recording is still starting. Try again in a moment."
        case .declined:
            return "Screen recording was not allowed. It will be asked again on the next launch."
        case .unavailable(let reason):
            return reason
        case .off:
            return TestlabSDKCore.shared.activeConfig?.enableScreenRecording == false
                ? "Screen recording is off in this app."
                : "Screen recording is not running."
        }
    }

    func setManualRing(_ ring: DashcamRing?) {
        lock.lock()
        manualRing = ring
        lock.unlock()
    }
}
#endif

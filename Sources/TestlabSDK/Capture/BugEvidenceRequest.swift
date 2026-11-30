#if canImport(UIKit)
import UIKit

/// The desktop's `request_screenshot` with a `bug_id` (ios-129, Android `fc80076`): evidence,
/// taken now, for a bug that already exists.
///
/// Two captures, as Android takes, each attached to the bug as soon as it has a record. Attaching
/// is what queues its bytes for the desktop (FR-044) and keeps it from eviction (FR-047), so
/// nothing else is needed to send it; unpaired, it waits and goes on the next connection.
/// - **The screenshot** is an ordinary library capture (`source: .sdk`), the same one a plain
///   `request_screenshot` takes, now linked to the bug.
/// - **The dashcam's last seconds**, when the dashcam is recording: the clip "Report bug" attaches
///   (ios-127), cut at the moment of the request. It stays `auto_evidence`, so it is filed for the
///   bug without becoming a library row, like the clip on a report filed from the device.
///
/// The bug need not be on this device. The desktop owns the report; the device may have cleared
/// its copy. `media_chunk` carries the `bug_id`, which is all the desktop needs to place the file.
enum BugEvidenceRequest {

    /// - Parameters:
    ///   - candidateWindows: injectable only so this is testable; see `ScreenshotRecorder`.
    ///   - dashcam: the ring to clip, by default whatever is recording. `nil`: no clip.
    ///   - completion: on main, once both captures have settled, with those that were attached.
    static func fulfil(
        bugId: UUID,
        store: DeviceStore,
        stamp: TestlabSDKCore.CaptureStamp = TestlabSDKCore.shared.captureStamp(),
        candidateWindows: [UIWindow]? = BugEvidenceRequest.candidateWindowsForTesting,
        dashcam: (ring: DashcamRing, queue: DispatchQueue)? = BugEvidenceRequest.liveRing(),
        completion: (([ScreenCapture]) -> Void)? = nil
    ) {
        let screenContext = UserActionCapture.currentScreenContext()
        let group = DispatchGroup()
        let lock = NSLock()
        var attached: [ScreenCapture] = []
        let attach: (ScreenCapture) -> Void = { capture in
            guard store.captures.attach(captureId: capture.captureId, toBug: bugId),
                  let record = store.captures.all.first(where: { $0.captureId == capture.captureId })
            else { return }
            lock.lock(); attached.append(record); lock.unlock()
        }

        if let source = dashcam {
            group.enter()
            Dashcam.exportClip(
                from: source.ring, on: source.queue, store: store,
                stamp: stamp, screenContext: screenContext
            ) { clip in
                if let clip = clip {
                    MediaImporter.file([clip], store: store)
                    attach(clip)
                }
                group.leave()
            }
        }

        group.enter()
        ScreenshotRecorder.capture(
            screenContext: screenContext,
            stamp: stamp,
            candidateWindows: candidateWindows
        ) { result in
            if case .success(let capture) = result { attach(capture) }
            group.leave()
        }

        group.notify(queue: .main) {
            lock.lock(); let result = attached; lock.unlock()
            completion?(result)
        }
    }

    /// Test seam: host windows for a request that arrives through `TestlabSDKCore.perform`, which a
    /// test bundle has none of.
    static var candidateWindowsForTesting: [UIWindow]?

    static func liveRing() -> (ring: DashcamRing, queue: DispatchQueue)? {
        #if canImport(ReplayKit)
        return DashcamRecorder.shared.activeRing
        #else
        return nil
        #endif
    }
}
#endif

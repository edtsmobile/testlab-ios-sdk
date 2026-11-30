#if canImport(UIKit)
import UIKit

/// Takes a screenshot and admits it to the capture library (FR-040, FR-042, FR-043, FR-047).
///
/// Or, with an ephemeral `source` (ios-114), takes one and hands it back without a library record.
///
/// The order matters and is the whole of this type: render on the main thread, then leave it —
/// PNG encoding and disk I/O are not main-thread work (FR-029, SC-017), and a tester who taps
/// the shutter during a busy frame must not see the host stutter.
enum ScreenshotRecorder {

    /// Everything after the render happens here. Serial, so two fast taps cannot interleave two
    /// writes into one eviction pass.
    static let queue = DispatchQueue(label: "com.testlabsdk.capture.screenshots", qos: .utility)

    /// - Parameter completion: called on the main queue, so a caller can update UI directly.
    /// - Parameter candidateWindows: injectable only so this path is testable — window
    ///   enumeration returns nothing in a test bundle with no app host. The public
    ///   `TestlabSDK.captureScreenshot()` never passes it.
    static func capture(
        screenContext: String,
        stamp: TestlabSDKCore.CaptureStamp? = nil,
        source: ScreenCapture.Source = .sdk,
        candidateWindows: [UIWindow]? = nil,
        completion: ((Result<ScreenCapture, ScreenshotError>) -> Void)? = nil
    ) {
        // At the request, not after the write: a test case accepted meanwhile is not this one's.
        let stamp = stamp ?? TestlabSDKCore.shared.captureStamp()
        let finish: (Result<ScreenCapture, ScreenshotError>) -> Void = { result in
            DispatchQueue.main.async { completion?(result) }
        }

        // The render must be on the main thread; a host may reasonably call the public API from
        // anywhere.
        let renderOnMain: () -> UIImage? = {
            ScreenshotCapturer.captureHostWindows(candidateWindows: candidateWindows)
        }
        let image: UIImage?
        if Thread.isMainThread {
            image = renderOnMain()
        } else {
            image = DispatchQueue.main.sync(execute: renderOnMain)
        }

        guard let image = image else {
            finish(.failure(.noHostContent))
            return
        }

        queue.async {
            guard let store = TestlabSDKCore.shared.deviceStore else {
                finish(.failure(.noHostContent))
                return
            }
            guard let data = image.pngData() else {
                finish(.failure(.renderProducedNoImage))
                return
            }

            let id = UUID()
            let written: (url: URL, byteSize: Int)
            do {
                written = try store.captures.files.write(data, forCaptureId: id)
            } catch {
                finish(.failure(.couldNotWriteFile(error.localizedDescription)))
                return
            }

            let capture = ScreenCapture(
                captureId: id,
                type: .screenshot,
                sessionId: stamp.sessionId,
                desktopTestCaseId: stamp.testCaseId,
                deviceId: TestlabSDKCore.shared.deviceId,
                screenContext: screenContext,
                appBuild: CrashCapture.appBuild,
                byteSize: written.byteSize,
                localPath: written.url.path,
                source: source
            )

            // Ephemeral (ios-114's auto evidence): the bytes and nothing else. No record, so it is
            // not in the library, not counted against its cap and cannot evict. Filing the report
            // adds the record; backing out deletes the bytes (`MediaImporter`).
            guard !source.isEphemeral else {
                finish(.success(capture))
                return
            }

            do {
                try store.captures.add(capture)
                finish(.success(capture))
            } catch let error as CaptureLibraryError {
                // The library refused it, so the bytes just written are not claimed by any
                // record — remove them rather than leaving an orphan for the next start to sweep.
                store.captures.files.delete(captureId: id)
                finish(.failure(.library(error)))
            } catch {
                store.captures.files.delete(captureId: id)
                finish(.failure(.couldNotWriteFile(error.localizedDescription)))
            }
        }
    }
}

#endif

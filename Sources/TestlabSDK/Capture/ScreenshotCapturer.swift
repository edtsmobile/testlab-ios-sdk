import Foundation

#if canImport(UIKit)
import UIKit
#endif

/// Why a screenshot could not be taken.
///
/// FR-047 requires a blocked capture to "surface a clear, actionable message and MUST NOT
/// crash/disrupt the host app" — so every failure here is a value the overlay can show, never a
/// trap or a silent `nil`.
///
/// Declared outside the UIKit guard: it is part of the public surface `TestlabSDK.captureScreenshot`
/// reports through, and that signature must exist on every platform the package compiles for.
public enum ScreenshotError: Error, Equatable {

    /// Nothing of the host's is on screen — the app is backgrounded, or between windows.
    case noHostContent

    /// `UIGraphicsImageRenderer` produced no bytes. Rare, and worth naming rather than reporting
    /// as an empty capture the tester would think they took.
    case renderProducedNoImage

    /// The library refused it (cap, protected evidence) — carried verbatim so the overlay can
    /// tell the tester what to delete.
    case library(CaptureLibraryError)

    /// The bytes could not be written to disk.
    case couldNotWriteFile(String)

    /// What the overlay shows the tester. Actionable where it can be (FR-047).
    public var message: String {
        switch self {
        case .noHostContent:
            return "Nothing to capture: the app has no visible content right now."
        case .renderProducedNoImage:
            return "The screen could not be rendered. Try again."
        case .couldNotWriteFile(let reason):
            return "Could not save the screenshot: \(reason)"
        case .library(.captureExceedsEntireLimit(let byteSize, let limitBytes)):
            return "This screenshot is \(ScreenshotError.mb(byteSize)) but the whole library is "
                + "capped at \(ScreenshotError.mb(limitBytes)). Raise the cap to keep it."
        case .library(.libraryFullOfProtectedEvidence(let needed, let reclaimable)):
            return "The capture library is full and the rest is attached to bugs. Delete some "
                + "captures to free \(ScreenshotError.mb(needed)) "
                + "(\(ScreenshotError.mb(reclaimable)) can be freed automatically)."
        }
    }

    private static func mb(_ bytes: Int) -> String {
        String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }
}

#if canImport(UIKit)

/// Takes a screenshot of the **host app**, excluding the SDK's own overlay (FR-040, FR-046, R15).
///
/// `UIGraphicsImageRenderer` + `drawHierarchy(in:afterScreenUpdates:)` over the host's windows,
/// per R15 — available at the iOS 13 floor, no permission, no system prompt.
///
/// ## Why the overlay is excluded for free
///
/// It lives in its own `UIWindow` (R17), so it is simply not among the windows enumerated here.
/// That is the whole mechanism — there is no compositing step to remember to skip, which is what
/// makes FR-046 hold by construction rather than by vigilance.
///
/// ## Documented coverage boundary (Principle II)
///
/// `AVPlayerLayer` and DRM-protected content render **blank** under `drawHierarchy`. Android's
/// `View.draw` has the matching hole for `SurfaceView`/`TextureView`. This is a *matched* boundary
/// recorded in R15 and `sdk-public-api.md`, not an iOS surprise — and it cannot be detected
/// cheaply from here, so it is documented rather than reported.
enum ScreenshotCapturer {

    /// Renders the host's windows into one image. **Main thread only** — UIKit rendering is.
    ///
    /// - Returns: the composited image, or `nil` when the host has nothing on screen.
    /// - Parameter candidateWindows: injectable for the same reason `SDKWindows.hostWindows`
    ///   takes one — window enumeration returns nothing in a test bundle with no app host.
    static func captureHostWindows(candidateWindows: [UIWindow]? = nil) -> UIImage? {
        let windows = SDKWindows.hostWindows(from: candidateWindows)
        guard let reference = windows.first else { return nil }

        let bounds = reference.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        let format = UIGraphicsImageRendererFormat.default()
        // The device's own scale, so the capture matches what the tester saw rather than being
        // silently downsampled.
        format.scale = reference.screen.scale
        format.opaque = true

        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            for window in windows {
                // `afterScreenUpdates: false`: `true` forces a synchronous commit of pending
                // layout on the host's windows, which on a busy frame is a visible hitch in the
                // app under test — and FR-029/SC-017 say the SDK must not degrade the host.
                // Everything on screen has already been committed by definition.
                window.drawHierarchy(in: bounds, afterScreenUpdates: false)
            }
        }
    }
}

#endif

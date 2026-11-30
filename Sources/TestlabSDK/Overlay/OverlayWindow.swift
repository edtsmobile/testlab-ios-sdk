#if canImport(UIKit)
import UIKit

/// The SDK's own `UIWindow` — the single decision R17 makes, and the one three requirements rest
/// on at once:
///
/// - **FR-049b** — renders above the host's content without the host relayouting, wrapping its
///   root view, or subclassing anything of ours. A window sits above the host by construction.
/// - **FR-046** — trivially excluded from screenshots, because it simply is not among the host
///   windows ios-012 will enumerate. `isOverlayWindow(_:)` below is how that stays true.
/// - **FR-049/049a** — identical presentation from a SwiftUI or a UIKit host, because a window
///   sits above both and neither one hosts it.
///
/// Moving the overlay into the host's view hierarchy breaks all three at once. It is called out
/// in `CONSTITUTION.md` for that reason.
///
/// ## Two things this window must never do
///
/// **Never become key.** `TestlabSDK.start` is called from `didFinishLaunchingWithOptions`, often
/// *before* the host makes its own window key. `makeKeyAndVisible()` here would take first
/// responder status away from the host — the SDK breaking the app it exists to observe. Shown
/// with `isHidden = false` instead.
///
/// **Never swallow a touch it does not own.** A full-screen window that hit-tests to itself would
/// eat every tap in the host app. See `OverlayPassthroughView`.
final class OverlayWindow: UIWindow, SDKOwnedWindow {

    /// `.normal + 1`, per R17. Above the host's content, below system UI like the status bar and
    /// alerts — a debug overlay that covered a system alert would be a bug, not a feature.
    static let level = UIWindow.Level.normal + 1

    /// Whether a window belongs to the SDK.
    ///
    /// The exclusion predicate for **both** FR-046 (screenshots skip it) and ios-006's user-action
    /// capture. Now delegates to `SDKWindows`, which lives beneath `Capture/` — conformance to
    /// `SDKOwnedWindow` above is what actually marks this window, so capture no longer has to know
    /// this type exists. See `SDKOwnedWindow.swift`.
    static func isOverlayWindow(_ window: UIWindow?) -> Bool {
        SDKWindows.isOwnedBySDK(window)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    @available(iOS 13.0, *)
    override init(windowScene: UIWindowScene) {
        super.init(windowScene: windowScene)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("OverlayWindow is created by the SDK, never from a storyboard")
    }

    private func configure() {
        windowLevel = OverlayWindow.level
        backgroundColor = .clear
        // The window is always "visible"; what is visible *in* it is the FAB and, when opened,
        // the sheet. Everything else passes through.
        isOpaque = false
    }

    /// Passthrough. If the point does not land on something of ours, return `nil` so UIKit keeps
    /// looking **down** the window stack and the host receives the touch as though the SDK were
    /// not installed.
    ///
    /// Without this the host app becomes untouchable the moment the SDK is added — the most
    /// severe failure available to an embedded SDK, and one that would present as "the app is
    /// frozen" rather than as anything pointing at the overlay.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        return hit === self ? nil : hit
    }
}

/// A container whose own background is not interactive.
///
/// `UIView.hitTest` returns the deepest view containing the point, falling back to the container
/// itself. That fallback is the whole problem: it means "the tester touched an empty part of the
/// overlay", which for a passthrough overlay must read as "the tester touched the host app".
/// Not `final`: `ToastView` is a passthrough overlay too — a message must never block the app
/// underneath while it fades.
class OverlayPassthroughView: UIView {

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        return hit === self ? nil : hit
    }
}

#endif

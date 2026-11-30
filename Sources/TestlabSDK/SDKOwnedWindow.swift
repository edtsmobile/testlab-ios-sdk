#if canImport(UIKit)
import UIKit

/// A window the SDK owns rather than the host.
///
/// ## Why this exists instead of a direct type check
///
/// Two capture paths need to know "is this window ours": user-action capture must not record the
/// tester driving the overlay (ios-006/008), and screenshots must exclude the overlay from the
/// image (FR-046, ios-012). Both live in `Capture/`.
///
/// Asking `window is OverlayWindow` makes **Capture depend on Overlay**, which inverts the layer
/// chain `CONSTITUTION.md` sets out: `Integration → Overlay / Transport → Capture → store`, where
/// capture "never reaches up into Overlay or Transport; it emits, they consume".
/// ios-008 introduced exactly that reference and it was wrong; this protocol repairs it. Capture
/// now depends on an abstraction declared beneath it, and `Overlay` conforms — the dependency
/// points the way the constitution says it must.
///
/// It also means a future SDK-owned window (a pairing scanner, say) is excluded by conforming,
/// with no capture path edited and no second copy of "is this ours" to get wrong.
protocol SDKOwnedWindow: AnyObject {}

enum SDKWindows {

    /// Whether a window belongs to the SDK. The single exclusion predicate for FR-046 and for
    /// user-action capture — deliberately one function, because two copies is how one of them
    /// ends up wrong.
    static func isOwnedBySDK(_ window: UIWindow?) -> Bool {
        window is SDKOwnedWindow
    }

    /// Every window the **host** has on screen, back to front, excluding the SDK's own.
    ///
    /// The z-order matters: a screenshot composites these in the order returned, so getting it
    /// backwards would paint a presented sheet *under* the content it covers.
    ///
    /// - Parameter candidates: the windows to choose from. Defaults to the application's, and is
    ///   injectable because **neither enumeration API works in a test bundle with no app host**:
    ///   measured on the simulator, `connectedScenes` and `UIApplication.windows` are both empty
    ///   there even for a window with a live `windowScene`. Separating "which windows exist"
    ///   (the environment's answer) from "which of them do we photograph" (ours) is what makes
    ///   FR-046 assertable at all — and the second is the part worth asserting.
    static func hostWindows(from candidates: [UIWindow]? = nil) -> [UIWindow] {
        (candidates ?? allWindows())
            .filter { !isOwnedBySDK($0) && !$0.isHidden && $0.alpha > 0.01 }
            .sorted { $0.windowLevel < $1.windowLevel }
    }

    /// The **union** of both window lists, de-duplicated.
    ///
    /// Not "scenes, falling back to `UIApplication.windows` when empty": a window created without
    /// a `windowScene` — which a host at the iOS 13 floor may legitimately still do, and which
    /// `UIApplication.windows` reports but no scene does — would then be invisible to the SDK
    /// whenever *any* scene had a window of its own. A screenshot missing part of the host's UI
    /// is a wrong capture presented as evidence, so the safe direction here is to over-collect
    /// and let the visibility filter above decide.
    ///
    /// `UIApplication.windows` is deprecated from iOS 15 and kept deliberately: it is the only
    /// source for a scene-less window, and iOS 13 is the floor (FR-050a).
    private static func allWindows() -> [UIWindow] {
        let sceneWindows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)

        var seen = Set<ObjectIdentifier>()
        return (sceneWindows + legacyWindows()).filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    @available(iOS, deprecated: 15.0)
    private static func legacyWindows() -> [UIWindow] {
        UIApplication.shared.windows
    }
}

#endif

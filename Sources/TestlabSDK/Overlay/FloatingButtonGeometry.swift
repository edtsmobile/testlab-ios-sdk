import CoreGraphics

/// Edge insets, without UIKit.
///
/// `UIEdgeInsets` would drag this whole file behind `#if canImport(UIKit)` and out of the macOS
/// test run — the same reason ios-006 gave `UserActionTarget` its own UIKit-free shape.
struct OverlayInsets: Equatable {

    var top: CGFloat
    var left: CGFloat
    var bottom: CGFloat
    var right: CGFloat

    static let zero = OverlayInsets(top: 0, left: 0, bottom: 0, right: 0)

    init(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }
}

/// The floating button's placement arithmetic (FR-027a).
///
/// Split from the view because "snaps to the **nearest** edge" and "always stays reachable" are
/// what FR-027a actually promises, and neither needs a screen, a window or a gesture recogniser
/// to check. The UIKit half is then only plumbing.
enum FloatingButtonGeometry {

    enum Edge {
        case left
        case right
    }

    /// The design's `translateX`: `±26` idle — half of the 52 pt button, so it rests half
    /// off-screen and is unmistakably not part of the host's UI — and `±4` awake.
    static func restOffset(edge: Edge, isIdle: Bool) -> CGFloat {
        let magnitude: CGFloat = isIdle ? 26 : 4
        return edge == .left ? -magnitude : magnitude
    }

    /// Whichever edge the button's centre is closer to. Ties go right, matching the design's
    /// initial `fab-right` state.
    static func nearestEdge(toCenterX centerX: CGFloat, in bounds: CGRect) -> Edge {
        centerX < bounds.midX ? .left : .right
    }

    /// Vertical position as a 0…1 ratio of the travel available to the button, so it returns to
    /// the same *relative* place after a rotation rather than to the same pixel — which on the
    /// shorter axis would put it off-screen.
    static func centerYRatio(
        forCenterY centerY: CGFloat, in bounds: CGRect, safeArea: OverlayInsets, size: CGFloat
    ) -> CGFloat {
        let travel = travelHeight(in: bounds, safeArea: safeArea, size: size)
        guard travel > 0 else { return 0.5 }
        let minY = bounds.minY + safeArea.top + size / 2
        return clamp((centerY - minY) / travel, lower: 0, upper: 1)
    }

    /// Where the button rests, clamped inside the safe area on both axes.
    ///
    /// The clamp matters more than it looks: a FAB dragged under a notch or the home indicator is
    /// one the tester cannot pick up again, and on a shipped build the only recovery would be
    /// reinstalling the host app.
    static func restingFrame(
        edge: Edge,
        centerYRatio: CGFloat,
        in bounds: CGRect,
        safeArea: OverlayInsets,
        size: CGFloat
    ) -> CGRect {
        let travel = travelHeight(in: bounds, safeArea: safeArea, size: size)
        let minY = bounds.minY + safeArea.top + size / 2
        let centerY = minY + travel * clamp(centerYRatio, lower: 0, upper: 1)

        let centerX: CGFloat
        switch edge {
        case .left:  centerX = bounds.minX + safeArea.left + size / 2
        case .right: centerX = bounds.maxX - safeArea.right - size / 2
        }

        return CGRect(x: centerX - size / 2, y: centerY - size / 2, width: size, height: size)
    }

    private static func travelHeight(
        in bounds: CGRect, safeArea: OverlayInsets, size: CGFloat
    ) -> CGFloat {
        max(0, bounds.height - safeArea.top - safeArea.bottom - size)
    }

    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }
}

/// How far the sheet is open (FR-027f).
///
/// Also UIKit-free, and for the same reason: which detent a drag should land on is a rule, and
/// rules deserve tests that run everywhere.
enum OverlaySheetDetent {

    /// `.sdk-overlay.open { height: 50% }`.
    case partial
    /// `.sdk-overlay.open.expanded { height: 100% }`.
    case expanded
    /// Not presented.
    case dismissed

    var heightRatio: CGFloat {
        switch self {
        case .partial:   return 0.5
        case .expanded:  return 1
        case .dismissed: return 0
        }
    }

    /// Where a drag ends up: past a third of the sheet's own height in either direction commits,
    /// anything less springs back.
    ///
    /// Distance-based rather than position-based so the gesture feels the same from either
    /// detent, and so a short flick near the top of the screen does not read as a dismissal.
    static func resolve(
        from start: OverlaySheetDetent, translation: CGFloat, sheetHeight: CGFloat
    ) -> OverlaySheetDetent {
        let threshold = max(1, sheetHeight / 3)
        guard abs(translation) >= threshold else { return start }

        // Downward drags (positive translation) always reduce; upward always increase.
        if translation > 0 {
            return start == .expanded ? .partial : .dismissed
        }
        return start == .partial ? .expanded : start
    }
}

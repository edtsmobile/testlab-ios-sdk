#if canImport(UIKit)
import UIKit

/// The circular button in an overlay screen's header — back on a detail page, close on a sheet
/// (ios-091).
///
/// **Five screens hand-rolled this, and four of them had the size wrong.** The design file states
/// it twice — `.detail-page-back` and `.sdk-close-btn` are both `32px` — and what shipped was:
///
/// | screen | control | was | design |
/// |---|---|---|---|
/// | `RecordDetailView` | back | 32 | 32 ✅ |
/// | `CaptureLibraryView` | back | **34** | 32 |
/// | `CrashReportView` | back | **28** | 32 |
/// | `CrashHistorySheet` (a page with a back chip since ios-151) | close | **28** | 32 |
/// | `SessionHistorySheet` | close | **28** | 32 |
///
/// Nothing asserted any of them, so nothing noticed. That is ios-054's argument again, one layer
/// in, and with a stronger version of the evidence: there was a documented number to be wrong
/// against, and four copies were.
///
/// Android reached the same place independently at `e907632` (`SdkCircularBackButton` /
/// `SdkCircularCloseButton`) — which is why this is a shared component rather than a tidy-up.
final class OverlayHeaderChip: UIButton {

    /// What the chip is for. The two differ in glyph and in **which border token** the design gives
    /// them — a back chip takes `--border`, a close chip `--border-hi` — and in nothing else.
    enum Kind {
        case back
        case close
    }

    /// `.detail-page-back { width: 32px; height: 32px }` and `.sdk-close-btn` likewise.
    static let size: CGFloat = 32

    private let kind: Kind

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: CGRect(x: 0, y: 0, width: OverlayHeaderChip.size, height: OverlayHeaderChip.size))
        switch kind {
        case .back:
            setImage(OverlayGlyph.chevronLeft.image(size: CGSize(width: 16, height: 16)), for: .normal)
            accessibilityLabel = "Back"
        case .close:
            setImage(OverlayGlyph.close.image(size: CGSize(width: 12, height: 12)), for: .normal)
            accessibilityLabel = "Close"
        }
        layer.cornerRadius = OverlayHeaderChip.size / 2
        layer.borderWidth = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        tintColor = (kind == .close ? theme.muted : theme.foreground).uiColor
        backgroundColor = theme.surfaceRaised.uiColor
        layer.borderColor = (kind == .back ? theme.border : theme.borderHigh).uiColor.cgColor
    }

    /// Lays the chip out at the design's size, leading or trailing, at a given vertical offset —
    /// so a screen states *where* it goes and never *how big it is*.
    func layout(leadingIn container: CGRect, x: CGFloat, y: CGFloat) {
        frame = CGRect(x: x, y: y, width: OverlayHeaderChip.size, height: OverlayHeaderChip.size)
    }

    func layout(trailingIn container: CGRect, inset: CGFloat, y: CGFloat) {
        frame = CGRect(
            x: container.width - inset - OverlayHeaderChip.size, y: y,
            width: OverlayHeaderChip.size, height: OverlayHeaderChip.size
        )
    }

    // MARK: - Test seams

    var kindForTesting: Kind { kind }
}

#endif

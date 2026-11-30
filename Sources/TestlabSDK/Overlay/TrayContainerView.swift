#if canImport(UIKit)
import UIKit

/// The bottom tray every modal panel in the overlay sits in (ios-054).
///
/// `CrashHistorySheet`, `SessionHistorySheet` and `CrashTray` each built the same three things —
/// a dimmed backdrop that closes on tap, a panel pinned to the bottom with its top corners
/// rounded, and a grab handle — and the third copy had already drifted: its backdrop was `0.45`
/// where the others were `0.5`, and its handle took `muted` where the others took `borderHigh`.
/// Nothing asserted either value, so the drift was invisible. **That is the argument for this
/// class, not tidiness:** three copies of a rule means the rule has three chances to be wrong.
///
/// `OverlaySheetView` is deliberately **not** one of these. It has no backdrop at all, it is
/// draggable between detents, and it is the overlay's primary surface rather than something
/// presented over it — folding it in would mean a base class whose backdrop half is unused by its
/// largest subclass.
///
/// Subclasses add their content to `contentView` and answer `panelHeight(forWidth:)`. Everything
/// above the content — geometry, colour, the tap-to-close — is settled here once.
class TrayContainerView: UIView {

    /// Below the handle. Subclasses lay out inside `contentView`, whose origin is already here, so
    /// none of them repeats the number.
    static let contentTop: CGFloat = 20
    static let handleSize = CGSize(width: 36, height: 5)
    /// The two older trays' value. The third's `0.45` was not a decision — see the class note.
    static let backdropAlpha: CGFloat = 0.5

    var onClose: (() -> Void)?

    private let backdrop = UIView()
    private let panel = UIView()
    private let handle = UIView()

    /// Where a subclass puts its own views. The panel itself, so existing layout code that framed
    /// against `panel.bounds` keeps meaning the same thing.
    var contentView: UIView { panel }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backdrop.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handleCloseTap))
        )
        addSubview(backdrop)

        panel.layer.cornerRadius = OverlayTheme.Radius.extraLarge
        panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        addSubview(panel)

        handle.layer.cornerRadius = TrayContainerView.handleSize.height / 2
        handle.isUserInteractionEnabled = false
        panel.addSubview(handle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    /// How tall the panel should be. Content-driven in the history sheets, a fraction of the
    /// window in the crash tray — the one thing the three genuinely disagreed about.
    func panelHeight(forWidth width: CGFloat) -> CGFloat {
        bounds.height / 2
    }

    /// Called after the panel has its frame, for subclasses to lay out inside `contentView`.
    func layoutTrayContents() {}

    func applyTrayTheme(_ theme: OverlayTheme) {
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(TrayContainerView.backdropAlpha)
        panel.backgroundColor = theme.background.uiColor
        handle.backgroundColor = theme.borderHigh.uiColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds

        let height = panelHeight(forWidth: bounds.width)
        panel.frame = CGRect(
            x: 0, y: bounds.height - height, width: bounds.width, height: height
        )
        let size = TrayContainerView.handleSize
        handle.frame = CGRect(
            x: (bounds.width - size.width) / 2, y: 8, width: size.width, height: size.height
        )
        layoutTrayContents()
    }

    @objc private func handleCloseTap() { onClose?() }

    /// Subclasses route their own close affordances — a close button, a child view's back — through
    /// the same path the backdrop uses, so there is one way out rather than one per control.
    func closeTray() { onClose?() }

    // MARK: - Test seams

    func simulateBackdropTapForTesting() { handleCloseTap() }
    var panelFrameForTesting: CGRect { panel.frame }
    var handleFrameForTesting: CGRect { handle.frame }
    var backdropColorForTesting: UIColor? { backdrop.backgroundColor }
    var handleColorForTesting: UIColor? { handle.backgroundColor }
}

#endif

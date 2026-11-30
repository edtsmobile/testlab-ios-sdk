#if canImport(UIKit)
import UIKit

/// The design's `ro-banner`: says the tester is looking at an archived session, and carries the
/// one explicit action back to the live one (FR-027d).
///
/// FR-027d asks for read-only mode to be **clearly indicated** with an explicit way out, which is
/// why this is a full-width warning-coloured strip above the list and not a subtle badge: a tester
/// who does not notice they are in an archive reads "no new requests" as a capture failure and goes
/// hunting a bug in the SDK.
final class ReadOnlyBanner: UIView {

    private let icon = UIImageView()
    private let label = UILabel()
    private let exitButton = UIButton(type: .custom)
    private let rule = UIView()

    static let height: CGFloat = 34

    var onExit: (() -> Void)?

    /// See `CapturePausedBanner.onVisibilityChange` — showing a banner has to re-lay-out the sheet,
    /// or the content area keeps the height it had when the banner was hidden and the strip sits
    /// on top of the list instead of above it.
    var onVisibilityChange: (() -> Void)?

    init(theme: OverlayTheme) {
        super.init(frame: .zero)
        isHidden = true

        icon.image = OverlayGlyph.lock.image(size: CGSize(width: 12, height: 12))
        icon.contentMode = .scaleAspectFit

        label.font = .overlay(ofSize: 11, weight: .semibold)

        exitButton.setTitle("Exit Archive", for: .normal)
        exitButton.titleLabel?.font = .overlay(ofSize: 10, weight: .bold)
        exitButton.layer.cornerRadius = OverlayTheme.Radius.small
        exitButton.addTarget(self, action: #selector(handleExit), for: .touchUpInside)

        [icon, label, exitButton, rule].forEach(addSubview)
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        backgroundColor = theme.warn.withAlpha(0.12).uiColor
        icon.tintColor = theme.warn.uiColor
        label.textColor = theme.warn.uiColor
        rule.backgroundColor = theme.warn.withAlpha(0.3).uiColor
        exitButton.backgroundColor = theme.warn.uiColor
        exitButton.setTitleColor(theme.background.uiColor, for: .normal)
    }

    /// Shows the banner for `name`, or hides it when live.
    func show(sessionName: String?) {
        let wasHidden = isHidden
        defer { if wasHidden != isHidden { onVisibilityChange?() } }
        guard let name = sessionName else {
            isHidden = true
            return
        }
        // The design's wording plus the session's name: with several archived runs, "Read-Only
        // Session Archive" alone does not say *which* one is on screen.
        label.text = "Read-Only Archive · \(name)"
        isHidden = false
        setNeedsLayout()
    }

    @objc private func handleExit() { onExit?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 16
        icon.frame = CGRect(x: side, y: (bounds.height - 12) / 2, width: 12, height: 12)
        exitButton.frame = CGRect(
            x: bounds.width - side - 74, y: (bounds.height - 20) / 2, width: 74, height: 20
        )
        label.frame = CGRect(
            x: icon.frame.maxX + 6, y: 0,
            width: max(0, exitButton.frame.minX - icon.frame.maxX - 12), height: bounds.height
        )
        rule.frame = CGRect(
            x: 0, y: bounds.height - 1 / UIScreen.main.scale,
            width: bounds.width, height: 1 / UIScreen.main.scale
        )
    }

    // MARK: - Test seams

    var labelTextForTesting: String? { label.text }
    func simulateExitForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: exitButton)
    }
}

#endif

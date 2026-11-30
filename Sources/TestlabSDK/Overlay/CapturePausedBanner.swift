#if canImport(UIKit)
import UIKit

/// Says capture is paused, and carries the one action that undoes it (FR-027, FR-050b).
///
/// ## Why this exists at all
///
/// Paused capture that looked like running capture is the exact failure FR-050b describes: the
/// lists stop filling, and a tester who does not know why reads it as the SDK having broken. The
/// desktop can pause a device the tester is holding, so the device may be paused by someone who is
/// not in the room — which makes saying so on the device more important, not less.
///
/// ## Where its shape comes from
///
/// `design/mobile-sdk-qa.html` has **no paused state anywhere** — no banner, no FAB variant. Built
/// out of the design's existing vocabulary rather than invented: this is `ro-banner`'s strip, the
/// same full-bleed warning-coloured bar with one action, because it says the same kind of thing —
/// what you are looking at is not the live, moving picture you expect (the 2026-08-10 Decision on
/// building a screen the design does not have).
///
/// **Known limitation, the same one the active-test banner has:** with the sheet closed, nothing on
/// screen says capture is paused. The design gives the floating button no state to carry it, and
/// inventing one on iOS alone would put the two SDKs out of step. A question for the design owner.
final class CapturePausedBanner: UIView {

    static let height: CGFloat = 34

    private let icon = UIImageView()
    private let label = UILabel()
    private let resumeButton = UIButton(type: .custom)
    private let rule = UIView()

    var onResume: (() -> Void)?

    /// Fired when the banner appears or disappears, so the sheet re-lays-out and the content area
    /// actually gives up (or takes back) this strip's height. Without it the banner is shown over a
    /// list that was never re-measured — see the note on `show(paused:)`.
    var onVisibilityChange: (() -> Void)?

    init(theme: OverlayTheme) {
        super.init(frame: .zero)
        isHidden = true

        icon.image = OverlayGlyph.pause.image(size: CGSize(width: 12, height: 12))
        icon.contentMode = .scaleAspectFit

        label.font = .overlay(ofSize: 11, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail

        resumeButton.setTitle("Resume", for: .normal)
        resumeButton.titleLabel?.font = .overlay(ofSize: 10, weight: .bold)
        resumeButton.layer.cornerRadius = OverlayTheme.Radius.small
        resumeButton.addTarget(self, action: #selector(handleResume), for: .touchUpInside)

        [icon, label, resumeButton, rule].forEach(addSubview)
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        // `danger`, where the read-only banner is `warn`: an archive is a place the tester chose to
        // be, a pause is capture not happening.
        backgroundColor = theme.danger.withAlpha(0.12).uiColor
        icon.tintColor = theme.danger.uiColor
        label.textColor = theme.danger.uiColor
        rule.backgroundColor = theme.danger.withAlpha(0.3).uiColor
        resumeButton.backgroundColor = theme.danger.uiColor
        resumeButton.setTitleColor(theme.background.uiColor, for: .normal)
    }

    /// `setNeedsLayout()` on **this** view is not enough, and that is the whole reason
    /// `onVisibilityChange` exists: the banner's own height never changes, the sheet's frame never
    /// changes, so nothing marks the *sheet* dirty and its `layoutSubviews` — the only place that
    /// decides where the content area starts — never runs again.
    func show(paused: Bool) {
        let wasHidden = isHidden
        isHidden = !paused
        setNeedsLayout()
        if wasHidden != isHidden { onVisibilityChange?() }
    }

    @objc private func handleResume() { onResume?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 16
        icon.frame = CGRect(x: side, y: (bounds.height - 12) / 2, width: 12, height: 12)
        resumeButton.frame = CGRect(
            x: bounds.width - side - 62, y: (bounds.height - 20) / 2, width: 62, height: 20
        )
        // The consequence clause is the informative half — "nothing is being recorded" is what
        // stops a tester reading an unchanging list as a broken SDK. Truncating it away leaves the
        // least useful words on screen, so at 320 pt the banner drops it whole rather than showing
        // "…nothing is being r…". Found in a render at the iOS 13 floor's narrowest width.
        let available = max(0, resumeButton.frame.minX - icon.frame.maxX - 12)
        label.text = CapturePausedBanner.text(fitting: available, font: label.font)
        label.frame = CGRect(
            x: icon.frame.maxX + 6, y: 0, width: available, height: bounds.height
        )
        rule.frame = CGRect(
            x: 0, y: bounds.height - 1 / UIScreen.main.scale,
            width: bounds.width, height: 1 / UIScreen.main.scale
        )
    }

    static let fullText = "Capture Paused · nothing is being recorded"
    static let shortText = "Capture Paused"

    /// The longest of the two that actually fits. Pure, so the rule is testable without a screen.
    static func text(fitting width: CGFloat, font: UIFont) -> String {
        let measured = (fullText as NSString)
            .size(withAttributes: [.font: font])
            .width
        return measured <= width ? fullText : shortText
    }

    // MARK: - Test seams

    var labelTextForTesting: String? { label.text }
    func simulateResumeForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: resumeButton)
    }
}

#endif

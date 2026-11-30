#if canImport(UIKit)
import UIKit

/// The Accept/Decline prompt for a test case the desktop started (FR-012a).
///
/// Follows the design's `popup-overlay` + `popup-card`, the same vocabulary `ClearConfirmationView`
/// uses — and, like it, a view in the overlay's own window rather than a `UIAlertController`: there
/// is no host view controller to present from, and reaching for one would put SDK UI in the host's
/// hierarchy (FR-049b).
///
/// **Nothing here dismisses itself.** A test case waits for a person: the backdrop is deliberately
/// inert, so a stray tap outside the card cannot silently decline a case the tester meant to
/// accept. The only ways out are the two buttons, which is what "require an explicit Accept or
/// Decline" means.
final class TestCasePromptView: UIView {

    private let backdrop = UIView()
    private let panel = UIView()
    private let titleIcon = UIImageView()
    private let title = UILabel()
    private let caseTitle = UILabel()
    private let body = UILabel()
    private let constraintsStack = UIView()
    private var constraintRows: [(chip: UIView, label: UILabel)] = []
    private let declineButton = UIButton(type: .custom)
    private let acceptButton = UIButton(type: .custom)

    let testCase: PushedTestCase

    var onDecline: (() -> Void)?
    var onAccept: (() -> Void)?

    init(testCase: PushedTestCase, theme: OverlayTheme) {
        self.testCase = testCase
        super.init(frame: .zero)

        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.85)
        addSubview(backdrop)

        panel.backgroundColor = theme.surface.uiColor
        panel.layer.cornerRadius = OverlayTheme.Radius.large
        panel.layer.borderWidth = 1.5
        panel.layer.borderColor = theme.borderHigh.uiColor.cgColor
        addSubview(panel)

        titleIcon.image = OverlayGlyph.info.image(size: CGSize(width: 16, height: 16))
        titleIcon.tintColor = theme.accent.uiColor
        titleIcon.contentMode = .scaleAspectFit

        title.text = "Incoming Test Case"
        title.font = .overlay(ofSize: 14, weight: .bold)
        title.textColor = theme.foreground.uiColor

        caseTitle.text = testCase.title
        caseTitle.font = .overlay(ofSize: 12, weight: .semibold)
        caseTitle.textColor = theme.foreground.uiColor
        caseTitle.numberOfLines = 0

        body.text = "Accept running this test case from your desktop app? "
            + "This will monitor live network constraints."
        body.font = .overlay(ofSize: 12)
        body.textColor = theme.muted.uiColor
        body.numberOfLines = 0

        // A case with no listed constraints is still a case — the section simply does not appear,
        // rather than showing an empty box. `.tc-constraint-check` — a 14×14 accent-bordered,
        // accent-dim chip carries the checkmark; the label is just the constraint text.
        constraintRows = testCase.constraints.map { constraint in
            let chip = UIView()
            chip.layer.cornerRadius = 3
            chip.layer.borderWidth = 1
            chip.layer.borderColor = theme.accent.uiColor.cgColor
            chip.backgroundColor = theme.accent.withAlpha(0.12).uiColor
            let tick = UIImageView(image: OverlayGlyph.tick.image(size: CGSize(width: 8, height: 8)))
            tick.tintColor = theme.accent.uiColor
            tick.contentMode = .scaleAspectFit
            tick.frame = CGRect(x: 3, y: 3, width: 8, height: 8)
            chip.addSubview(tick)

            let label = UILabel()
            label.text = constraint
            label.font = UIFont.overlayMono(ofSize: 10, weight: .regular)
            label.textColor = theme.muted.uiColor
            label.numberOfLines = 0
            constraintsStack.addSubview(chip)
            constraintsStack.addSubview(label)
            return (chip, label)
        }

        declineButton.setTitle("Decline", for: .normal)
        declineButton.setTitleColor(theme.foreground.uiColor, for: .normal)
        declineButton.backgroundColor = theme.surfaceRaised.uiColor
        declineButton.addTarget(self, action: #selector(handleDecline), for: .touchUpInside)

        acceptButton.setTitle("Accept", for: .normal)
        acceptButton.setTitleColor(theme.textOnAccent.uiColor, for: .normal)
        acceptButton.backgroundColor = theme.accent.uiColor
        acceptButton.addTarget(self, action: #selector(handleAccept), for: .touchUpInside)

        for button in [declineButton, acceptButton] {
            button.titleLabel?.font = .overlay(ofSize: 14, weight: .semibold)
            button.layer.cornerRadius = OverlayTheme.Radius.medium
        }

        [titleIcon, title, caseTitle, body, constraintsStack, declineButton, acceptButton]
            .forEach(panel.addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    @objc private func handleDecline() { onDecline?() }
    @objc private func handleAccept() { onAccept?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds

        let width = min(320, bounds.width - 40)
        let inset: CGFloat = 20
        let inner = width - inset * 2

        titleIcon.frame = CGRect(x: inset, y: inset, width: 16, height: 16)
        title.frame = CGRect(x: inset + 22, y: inset - 1, width: inner - 22, height: 18)

        var y = title.frame.maxY + 10
        caseTitle.frame = CGRect(
            x: inset, y: y, width: inner,
            height: caseTitle.sizeThatFits(CGSize(width: inner, height: 200)).height
        )
        y = caseTitle.frame.maxY + 8

        body.frame = CGRect(
            x: inset, y: y, width: inner,
            height: body.sizeThatFits(CGSize(width: inner, height: 200)).height
        )
        y = body.frame.maxY + 10

        var constraintY: CGFloat = 0
        let textX: CGFloat = 20
        for (chip, label) in constraintRows {
            let height = max(14, label.sizeThatFits(CGSize(width: inner - textX, height: 100)).height)
            chip.frame = CGRect(x: 0, y: constraintY + (height - 14) / 2, width: 14, height: 14)
            label.frame = CGRect(x: textX, y: constraintY, width: inner - textX, height: height)
            constraintY = max(chip.frame.maxY, label.frame.maxY) + 4
        }
        constraintsStack.frame = CGRect(x: inset, y: y, width: inner, height: max(0, constraintY - 4))
        y = constraintsStack.frame.maxY + (constraintRows.isEmpty ? 0 : 18)
        if constraintRows.isEmpty { y += 8 }

        let buttonWidth = (inner - 10) / 2
        declineButton.frame = CGRect(x: inset, y: y, width: buttonWidth, height: 40)
        acceptButton.frame = CGRect(
            x: declineButton.frame.maxX + 10, y: y, width: buttonWidth, height: 40
        )
        y = acceptButton.frame.maxY + inset

        panel.frame = CGRect(
            x: (bounds.width - width) / 2, y: max(20, (bounds.height - y) / 2), width: width, height: y
        )
    }

    // MARK: - Test seams

    func simulateAcceptForTesting() { handleAccept() }
    func simulateDeclineForTesting() { handleDecline() }
    var caseTitleTextForTesting: String? { caseTitle.text }
    var constraintTextsForTesting: [String] { constraintRows.compactMap { $0.label.text } }
}

#endif

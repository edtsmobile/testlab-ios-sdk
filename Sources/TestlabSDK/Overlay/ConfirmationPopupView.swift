#if canImport(UIKit)
import UIKit

/// The overlay's confirmation popup — the design file's `confirm-popup` / `popup-card`.
///
/// A view in the overlay's own window rather than a `UIAlertController`: presenting an alert needs
/// a view controller to present from, and reaching for the host's would put SDK UI in the host's
/// hierarchy — the thing R17's separate window exists to avoid.
///
/// **Generalised at ios-097.** It was `ClearConfirmationView`, wired to one caller's wording:
/// FR-027b's per-tab clear. The capture library then needed the same popup for a delete, and a
/// second copy of a bordered panel with two buttons is the defect ios-054 and ios-091 were both
/// about — three trays and five header chips had already drifted apart on numbers nobody was
/// asserting. The caller supplies the words; this owns the shape.
final class ConfirmationPopupView: UIView {

    private let backdrop = UIView()
    private let panel = UIView()
    private let warningIcon = UIImageView()
    private let title = UILabel()
    private let body = UILabel()
    private let cancelButton = UIButton(type: .custom)
    private let confirmButton = UIButton(type: .custom)

    var onCancel: (() -> Void)?
    var onConfirm: (() -> Void)?

    /// - Parameters:
    ///   - confirmTitle: what the destructive button says. Never "OK" — a button that names the
    ///     act ("Clear", "Delete") is the last chance to notice it is the wrong one.
    ///   - isConfirmEnabled: false when there is nothing to act on, so the popup can still explain
    ///     itself rather than being suppressed.
    init(
        title titleText: String,
        body bodyText: String,
        confirmTitle: String,
        cancelTitle: String = "Cancel",
        isConfirmEnabled: Bool = true,
        theme: OverlayTheme
    ) {
        super.init(frame: .zero)

        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        backdrop.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handleCancel))
        )
        addSubview(backdrop)

        // `.popup-card { border: 1.5px solid var(--border-hi) }` — every popup built on this
        // pattern (this view, `SessionRenamePrompt`) had `border` at 1px instead (ios-dp-009).
        panel.backgroundColor = theme.surface.uiColor
        panel.layer.cornerRadius = OverlayTheme.Radius.large
        panel.layer.borderWidth = 1.5
        panel.layer.borderColor = theme.borderHigh.uiColor.cgColor
        addSubview(panel)

        // The design's warning-octagon glyph on `#clearConfirmPopup`'s title.
        warningIcon.image = OverlayGlyph.warningOctagon
            .image(size: CGSize(width: 20, height: 20))?
            .withRenderingMode(.alwaysTemplate)
        warningIcon.tintColor = theme.danger.uiColor
        warningIcon.contentMode = .scaleAspectFit

        title.text = titleText
        title.font = .overlay(ofSize: 15, weight: .semibold)
        title.textColor = theme.foreground.uiColor
        title.textAlignment = .center

        // Naming the count makes the consequence concrete, and says plainly what is *not* at
        // risk: crash reports and captures are a different durability class (FR-035a/c) and a
        // clear cannot reach them.
        body.text = bodyText
        body.font = .overlay(ofSize: 12)
        body.textColor = theme.muted.uiColor
        body.numberOfLines = 0
        body.textAlignment = .center

        cancelButton.setTitle(cancelTitle, for: .normal)
        cancelButton.setTitleColor(theme.foreground.uiColor, for: .normal)
        cancelButton.backgroundColor = theme.surfaceRaised.uiColor
        cancelButton.addTarget(self, action: #selector(handleCancel), for: .touchUpInside)

        confirmButton.setTitle(confirmTitle, for: .normal)
        confirmButton.setTitleColor(theme.textOnAccent.uiColor, for: .normal)
        confirmButton.backgroundColor = theme.danger.uiColor
        confirmButton.addTarget(self, action: #selector(handleConfirm), for: .touchUpInside)
        confirmButton.isEnabled = isConfirmEnabled
        confirmButton.alpha = isConfirmEnabled ? 1 : 0.5

        for button in [cancelButton, confirmButton] {
            button.titleLabel?.font = .overlay(ofSize: 14, weight: .semibold)
            button.layer.cornerRadius = OverlayTheme.Radius.medium
        }

        [warningIcon, title, body, cancelButton, confirmButton].forEach(panel.addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    @objc private func handleCancel() { onCancel?() }
    @objc private func handleConfirm() { onConfirm?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds

        let width = min(300, bounds.width - 64)
        let height: CGFloat = 192
        panel.frame = CGRect(
            x: (bounds.width - width) / 2, y: (bounds.height - height) / 2,
            width: width, height: height
        )
        warningIcon.frame = CGRect(x: (width - 20) / 2, y: 20, width: 20, height: 20)
        title.frame = CGRect(x: 16, y: 44, width: width - 32, height: 20)
        body.frame = CGRect(x: 16, y: 70, width: width - 32, height: 56)

        let buttonWidth = (width - 32 - 10) / 2
        cancelButton.frame = CGRect(x: 16, y: height - 56, width: buttonWidth, height: 40)
        confirmButton.frame = CGRect(
            x: cancelButton.frame.maxX + 10, y: height - 56, width: buttonWidth, height: 40
        )
    }

    // MARK: - Test seams

    func simulateConfirmForTesting() {
        guard confirmButton.isEnabled else { return }
        handleConfirm()
    }

    func simulateCancelForTesting() { handleCancel() }
    var cancelTitleForTesting: String? { cancelButton.title(for: .normal) }
    var confirmIsEnabledForTesting: Bool { confirmButton.isEnabled }
    var bodyTextForTesting: String? { body.text }
    /// ios-097 — the caller supplies these now, so a test can check the right words reached it.
    var titleTextForTesting: String? { title.text }
    var confirmTitleForTesting: String? { confirmButton.title(for: .normal) }
}

#endif

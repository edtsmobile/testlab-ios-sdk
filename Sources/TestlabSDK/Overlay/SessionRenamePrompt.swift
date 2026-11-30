#if canImport(UIKit)
import UIKit

/// The design's `renameSessionPopup` — renaming a session from the history list (FR-027d).
///
/// The design's `popup-card` again, and a `UITextField` rather than a `UIAlertController` with a
/// text field: there is no host view controller to present an alert from (FR-049b).
final class SessionRenamePrompt: UIView {

    private let backdrop = UIView()
    private let panel = UIView()
    private let title = UILabel()
    private let field = UITextField()
    private let cancelButton = UIButton(type: .custom)
    private let saveButton = UIButton(type: .custom)

    let session: RecordedSession

    var onCancel: (() -> Void)?
    var onCommit: ((String) -> Void)?

    init(session: RecordedSession, theme: OverlayTheme) {
        self.session = session
        super.init(frame: .zero)

        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        backdrop.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handleCancel))
        )
        addSubview(backdrop)

        // `.popup-card { border: 1.5px solid var(--border-hi) }` (ios-dp-009).
        panel.backgroundColor = theme.surface.uiColor
        panel.layer.cornerRadius = OverlayTheme.Radius.large
        panel.layer.borderWidth = 1.5
        panel.layer.borderColor = theme.borderHigh.uiColor.cgColor
        addSubview(panel)

        title.text = "Rename Session"
        title.font = .overlay(ofSize: 15, weight: .semibold)
        title.textColor = theme.foreground.uiColor

        // The design's `#renameSessionInput` starts empty with a placeholder, not pre-filled —
        // `onCommit` already treats an empty name as "keep the session unnamed" and surfaces a
        // toast rather than silently discarding it, so this is a pure UI change (ios-dp-009).
        field.placeholder = "Enter session name..."
        field.font = .overlay(ofSize: 13)
        field.textColor = theme.foreground.uiColor
        field.backgroundColor = theme.surfaceRaised.uiColor
        field.layer.cornerRadius = OverlayTheme.Radius.medium
        field.layer.borderWidth = 1
        field.layer.borderColor = theme.border.uiColor.cgColor
        field.autocorrectionType = .no
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        KeyboardDoneBar.dress(field, theme: theme)
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        field.leftViewMode = .always
        field.addTarget(self, action: #selector(handleSave), for: .editingDidEndOnExit)

        cancelButton.setTitle("Cancel", for: .normal)
        cancelButton.setTitleColor(theme.foreground.uiColor, for: .normal)
        cancelButton.backgroundColor = theme.surfaceRaised.uiColor
        cancelButton.addTarget(self, action: #selector(handleCancel), for: .touchUpInside)

        saveButton.setTitle("Save", for: .normal)
        saveButton.setTitleColor(theme.textOnAccent.uiColor, for: .normal)
        saveButton.backgroundColor = theme.accent.uiColor
        saveButton.addTarget(self, action: #selector(handleSave), for: .touchUpInside)

        for button in [cancelButton, saveButton] {
            button.titleLabel?.font = .overlay(ofSize: 14, weight: .semibold)
            button.layer.cornerRadius = OverlayTheme.Radius.medium
        }

        [title, field, cancelButton, saveButton].forEach(panel.addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        field.becomeFirstResponder()
        field.selectAll(nil)
    }

    @objc private func handleCancel() {
        field.resignFirstResponder()
        onCancel?()
    }

    @objc private func handleSave() {
        field.resignFirstResponder()
        onCommit?(field.text ?? "")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds

        let width = min(320, bounds.width - 48)
        let inset: CGFloat = 20
        let height: CGFloat = 172
        panel.frame = CGRect(
            x: (bounds.width - width) / 2, y: (bounds.height - height) / 2 - 60,
            width: width, height: height
        )
        title.frame = CGRect(x: inset, y: inset, width: width - inset * 2, height: 22)
        field.frame = CGRect(x: inset, y: 58, width: width - inset * 2, height: 40)

        let buttonWidth = (width - inset * 2 - 10) / 2
        cancelButton.frame = CGRect(x: inset, y: height - 60, width: buttonWidth, height: 40)
        saveButton.frame = CGRect(
            x: cancelButton.frame.maxX + 10, y: height - 60, width: buttonWidth, height: 40
        )
    }

    // MARK: - Test seams

    func simulateRenameForTesting(to name: String) {
        field.text = name
        handleSave()
    }
    func simulateCancelForTesting() { handleCancel() }
    var fieldTextForTesting: String? { field.text }
}

#endif

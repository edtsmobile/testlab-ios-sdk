#if canImport(UIKit)
import UIKit

/// How the Network or Logs list is grouped, chosen from a tray (ios-148).
///
/// The owner moved the three chips (Action, Base URL, Flat) off their own row and onto one icon
/// between the search field and the filter, so the list starts a row higher. The icon opens this:
/// one radio row per axis the tab offers, the current one marked. A choice applies at once and
/// closes the tray, since there is nothing else to confirm.
final class GroupModeTray: TrayContainerView {

    var onChoose: ((InspectorView.GroupMode) -> Void)?

    private let title = UILabel()
    private var rows: [(mode: InspectorView.GroupMode, row: RadioRow)] = []

    /// - Parameters:
    ///   - modes: what the tab offers: all three on Network, no Base URL on Logs.
    ///   - selected: what the list shows now.
    init(modes: [InspectorView.GroupMode], selected: InspectorView.GroupMode, theme: OverlayTheme) {
        super.init(frame: .zero)
        title.text = "Group by"
        title.font = .overlay(ofSize: 15, weight: .semibold)
        contentView.addSubview(title)
        for mode in modes {
            let row = RadioRow(title: mode.title, isSelected: mode == selected)
            row.addTarget(self, action: #selector(handleTap(_:)), for: .touchUpInside)
            contentView.addSubview(row)
            rows.append((mode, row))
        }
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        applyTrayTheme(theme)
        title.textColor = theme.foreground.uiColor
        rows.forEach { $0.row.apply(theme: theme) }
    }

    @objc private func handleTap(_ sender: RadioRow) {
        guard let mode = rows.first(where: { $0.row === sender })?.mode else { return }
        onChoose?(mode)
    }

    override func panelHeight(forWidth width: CGFloat) -> CGFloat {
        56 + CGFloat(rows.count) * (RadioRow.height + 6) + 10 + safeAreaInsets.bottom
    }

    override func layoutTrayContents() {
        let side: CGFloat = 16
        title.frame = CGRect(x: side, y: 20, width: contentView.bounds.width - side * 2, height: 22)
        var y: CGFloat = 56
        for entry in rows {
            entry.row.frame = CGRect(
                x: side, y: y, width: contentView.bounds.width - side * 2, height: RadioRow.height
            )
            y += RadioRow.height + 6
        }
    }

    // MARK: - Test seams

    var titlesForTesting: [String] { rows.map { $0.mode.title } }
    var selectedTitleForTesting: String? { rows.first { $0.row.isSelected }?.mode.title }
    func simulateChooseForTesting(_ title: String) {
        guard let row = rows.first(where: { $0.mode.title == title })?.row else { return }
        OverlaySheetView.invokeTouchUpInsideForTesting(on: row)
    }
}

/// One choice: a radio circle, filled when chosen, and its name.
final class RadioRow: UIControl {

    static let height: CGFloat = 48

    private let ring = UIView()
    private let dot = UIView()
    private let label = UILabel()

    init(title: String, isSelected: Bool) {
        super.init(frame: .zero)
        self.isSelected = isSelected
        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1
        ring.layer.cornerRadius = 10
        ring.layer.borderWidth = 2
        ring.isUserInteractionEnabled = false
        dot.layer.cornerRadius = 5
        dot.isUserInteractionEnabled = false
        dot.isHidden = !isSelected
        label.text = title
        label.font = .overlay(ofSize: 14, weight: isSelected ? .semibold : .regular)
        label.isUserInteractionEnabled = false
        [ring, dot, label].forEach(addSubview)
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        backgroundColor = (isSelected ? theme.accent.withAlpha(0.1) : theme.surface).uiColor
        layer.borderColor = (isSelected ? theme.accent : theme.border).uiColor.cgColor
        ring.layer.borderColor = (isSelected ? theme.accent : theme.muted).uiColor.cgColor
        dot.backgroundColor = theme.accent.uiColor
        label.textColor = theme.foreground.uiColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ring.frame = CGRect(x: 14, y: (bounds.height - 20) / 2, width: 20, height: 20)
        dot.frame = CGRect(x: ring.frame.midX - 5, y: ring.frame.midY - 5, width: 10, height: 10)
        label.frame = CGRect(
            x: ring.frame.maxX + 12, y: 0, width: max(0, bounds.width - ring.frame.maxX - 24), height: bounds.height
        )
    }
}

#endif

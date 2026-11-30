#if canImport(UIKit)
import UIKit

/// The New Bug Report's **TEST PLAN & TEST CASE** card (ios-128, Android `fc80076`).
///
/// Three states, Android's, each saying what a tap will do:
/// - **not paired:** "Desktop not connected", and a tap opens the pairing sheet over the form;
/// - **paired, nothing running:** "Runner Idle", and a tap says so;
/// - **a run in progress:** the plan's name, and the linked case or "None", and a tap opens the
///   picker.
///
/// The link is optional in every state. A bug found outside a run is still a bug.
final class BugTestPlanCard: UIView {

    enum Mode: Equatable {
        case disconnected
        case idle
        case running(plan: String, linked: RunnerState.TestCase?)
    }

    static let height: CGFloat = 58

    private let button = UIButton(type: .custom)
    private let icon = UIImageView()
    private let dot = UIView()
    private let heading = UILabel()
    private let detail = UILabel()
    private let pill = UILabel()
    private let chevron = UIImageView()

    private(set) var mode: Mode = .disconnected
    private var theme: OverlayTheme

    var onTap: (() -> Void)?

    init(theme: OverlayTheme) {
        self.theme = theme
        super.init(frame: .zero)
        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1
        icon.image = OverlayGlyph.camera.image(size: CGSize(width: 18, height: 18))
        icon.contentMode = .center
        dot.layer.cornerRadius = 4
        heading.lineBreakMode = .byTruncatingTail
        detail.lineBreakMode = .byTruncatingTail
        // Android's sentence is long for a 390 pt card; shrink a little before truncating it.
        detail.adjustsFontSizeToFitWidth = true
        detail.minimumScaleFactor = 0.85
        pill.font = .overlayMono(ofSize: 9, weight: .bold)
        pill.textAlignment = .center
        pill.layer.cornerRadius = 8
        pill.layer.borderWidth = 1
        pill.clipsToBounds = true
        chevron.image = OverlayGlyph.chevronDown.image(size: CGSize(width: 14, height: 14))
        chevron.contentMode = .center
        button.addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        [icon, dot, heading, detail, pill, chevron, button].forEach(addSubview)
        configure(.disconnected)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func configure(_ mode: Mode) {
        self.mode = mode
        switch mode {
        case .disconnected:
            heading.text = "Desktop not connected"
            detail.text = "Tap to scan QR code and connect to desktop runner"
            pill.text = "PAIR"
            accessibilityHint = "Opens pairing"
        case .idle:
            heading.text = "Runner Idle"
            detail.text = "Desktop connected · No active test plan running"
            pill.text = "IDLE"
            accessibilityHint = nil
        case .running(let plan, let linked):
            heading.text = plan
            detail.text = linked.map { "[\($0.id)] \($0.title)" } ?? "None (Optional · Tap to link test case)"
            pill.text = nil
            accessibilityHint = "Choose a test case"
        }
        let running: Bool
        if case .running = mode { running = true } else { running = false }
        icon.isHidden = mode != .disconnected
        dot.isHidden = mode == .disconnected
        pill.isHidden = running
        chevron.isHidden = !running
        button.accessibilityLabel = [heading.text, detail.text].compactMap { $0 }.joined(separator: ", ")
        apply(theme: theme)
        setNeedsLayout()
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        let running: Bool
        if case .running = mode { running = true } else { running = false }
        // Dimmer when there is nothing to link to, as Android's disabled-looking cards are.
        backgroundColor = running ? theme.surface.uiColor : theme.surface.withAlpha(0.6).uiColor
        layer.borderColor = (running ? theme.accent.withAlpha(0.5) : theme.border).uiColor.cgColor
        icon.tintColor = theme.accent.uiColor
        dot.backgroundColor = running ? theme.success.uiColor : theme.muted.withAlpha(0.4).uiColor
        heading.font = running ? .overlayMono(ofSize: 11, weight: .bold) : .overlay(ofSize: 13, weight: .semibold)
        heading.textColor = running ? theme.success.uiColor : theme.foreground.withAlpha(0.7).uiColor
        let linked: Bool
        if case .running(_, let chosen) = mode { linked = chosen != nil } else { linked = false }
        detail.font = running ? .overlay(ofSize: 13, weight: linked ? .semibold : .regular) : .overlay(ofSize: 11)
        switch mode {
        case .disconnected: detail.textColor = theme.accent.uiColor
        case .idle: detail.textColor = theme.muted.uiColor
        case .running: detail.textColor = linked ? theme.accent.uiColor : theme.muted.uiColor
        }
        pill.textColor = mode == .disconnected ? theme.accent.uiColor : theme.muted.uiColor
        pill.backgroundColor = theme.surfaceRaised.uiColor
        pill.layer.borderColor = theme.border.uiColor.cgColor
        chevron.tintColor = theme.accent.uiColor
    }

    @objc private func handleTap() { onTap?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = bounds
        var x: CGFloat = 14
        if !icon.isHidden {
            icon.frame = CGRect(x: x, y: (bounds.height - 20) / 2, width: 20, height: 20)
            x = icon.frame.maxX + 10
        }
        let running = !chevron.isHidden
        var trailing = bounds.width - 14
        if !pill.isHidden {
            let width = ceil(pill.intrinsicContentSize.width) + 16
            pill.frame = CGRect(x: trailing - width, y: (bounds.height - 18) / 2, width: width, height: 18)
            trailing = pill.frame.minX - 10
        }
        if running {
            chevron.frame = CGRect(x: trailing - 20, y: (bounds.height - 20) / 2, width: 20, height: 20)
            trailing = chevron.frame.minX - 8
        }
        if !dot.isHidden {
            // Beside the heading on a run, as Android's green dot; before both lines when idle.
            dot.frame = CGRect(x: x, y: running ? 14 : (bounds.height - 8) / 2, width: 8, height: 8)
            if !running { x = dot.frame.maxX + 10 }
        }
        let headingX = running ? dot.frame.maxX + 6 : x
        heading.frame = CGRect(x: headingX, y: 9, width: max(0, trailing - headingX), height: 18)
        detail.frame = CGRect(x: x, y: 29, width: max(0, trailing - x), height: 18)
    }

    // MARK: - Test seams

    var headingForTesting: String? { heading.text }
    var detailForTesting: String? { detail.text }
    var pillForTesting: String? { pill.isHidden ? nil : pill.text }
    func simulateTapForTesting() { OverlaySheetView.invokeTouchUpInsideForTesting(on: button) }
}

/// The searchable test case picker over the report (ios-128), Android's `TestCasePickerDialog`:
/// "None" first, so a tester can unlink, then the plan's cases, the running one marked.
final class TestCasePickerView: UIView, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {

    private let dimmer = UIButton(type: .custom)
    private let card = UIView()
    private let titleLabel = UILabel()
    private let subtitle = UILabel()
    private let closeButton = UIButton(type: .custom)
    private let searchField = UITextField()
    private let table = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()

    private let cases: [RunnerState.TestCase]
    private let selectedId: String?
    private let runningId: String?
    private var theme: OverlayTheme
    private(set) var filtered: [RunnerState.TestCase]

    /// `nil` is "None": the bug is filed without a case.
    var onSelect: ((String?) -> Void)?
    var onClose: (() -> Void)?

    init(runner: RunnerState, selectedId: String?, theme: OverlayTheme) {
        self.cases = runner.testCases
        self.filtered = runner.testCases
        self.selectedId = selectedId
        self.runningId = runner.activeTestCaseId
        self.theme = theme
        super.init(frame: .zero)

        dimmer.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
        dimmer.accessibilityLabel = "Close"
        card.layer.cornerRadius = OverlayTheme.Radius.medium
        card.layer.borderWidth = 1
        card.clipsToBounds = true
        titleLabel.text = "Select Test Case"
        titleLabel.font = .overlay(ofSize: 15, weight: .bold)
        subtitle.text = runner.testPlan.map { "\($0.name) (\(runner.testCases.count) cases)" }
        subtitle.font = .overlayMono(ofSize: 11, weight: .regular)
        subtitle.lineBreakMode = .byTruncatingTail
        closeButton.setImage(OverlayGlyph.close.image(size: CGSize(width: 12, height: 12)), for: .normal)
        closeButton.accessibilityLabel = "Close"
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
        searchField.font = .overlay(ofSize: 12)
        searchField.layer.cornerRadius = OverlayTheme.Radius.medium
        searchField.layer.borderWidth = 1
        searchField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        searchField.leftViewMode = .always
        searchField.clearButtonMode = .whileEditing
        searchField.returnKeyType = .done
        searchField.autocorrectionType = .no
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(handleSearch), for: .editingChanged)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = TestCasePickerView.rowHeight
        table.separatorStyle = .none
        table.register(TestCaseCell.self, forCellReuseIdentifier: TestCaseCell.reuseId)
        emptyLabel.font = .overlay(ofSize: 12)
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        [titleLabel, subtitle, closeButton, searchField, table, emptyLabel].forEach(card.addSubview)
        [dimmer, card].forEach(addSubview)
        apply(theme: theme)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    static let rowHeight: CGFloat = 52

    func apply(theme: OverlayTheme) {
        self.theme = theme
        dimmer.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        card.backgroundColor = theme.surface.uiColor
        card.layer.borderColor = theme.border.uiColor.cgColor
        titleLabel.textColor = theme.foreground.uiColor
        subtitle.textColor = theme.muted.uiColor
        closeButton.tintColor = theme.muted.uiColor
        searchField.backgroundColor = theme.background.uiColor
        searchField.textColor = theme.foreground.uiColor
        searchField.layer.borderColor = theme.border.uiColor.cgColor
        searchField.attributedPlaceholder = NSAttributedString(
            string: "Search test cases...",
            attributes: [.foregroundColor: theme.muted.withAlpha(0.6).uiColor]
        )
        KeyboardDoneBar.dress(searchField, theme: theme)
        table.backgroundColor = .clear
        emptyLabel.textColor = theme.muted.uiColor
        table.reloadData()
    }

    /// By title or id, ignoring case, as Android's filter.
    static func filter(_ cases: [RunnerState.TestCase], by query: String) -> [RunnerState.TestCase] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return cases }
        return cases.filter {
            $0.title.range(of: query, options: .caseInsensitive) != nil
                || $0.id.range(of: query, options: .caseInsensitive) != nil
        }
    }

    private var query: String { searchField.text ?? "" }

    private func refresh() {
        filtered = TestCasePickerView.filter(cases, by: query)
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        emptyLabel.text = "No test cases found matching \"\(trimmed)\""
        emptyLabel.isHidden = !(filtered.isEmpty && !trimmed.isEmpty)
        table.reloadData()
        setNeedsLayout()
    }

    @objc private func handleSearch() { refresh() }
    @objc private func handleClose() { onClose?() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    // MARK: Table

    /// Row 0 is "None" whatever the search says: unlinking must always be one tap away.
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        1 + filtered.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: TestCaseCell.reuseId, for: indexPath)
        guard let row = cell as? TestCaseCell else { return cell }
        if indexPath.row == 0 {
            row.configure(
                id: nil, title: "None (No test case linked)",
                detail: "Submit general bug without linking a test case",
                isRunning: false, isSelected: selectedId == nil, theme: theme
            )
        } else {
            let testCase = filtered[indexPath.row - 1]
            row.configure(
                id: testCase.id, title: testCase.title, detail: nil,
                isRunning: testCase.id == runningId, isSelected: testCase.id == selectedId, theme: theme
            )
        }
        return row
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        select(row: indexPath.row)
    }

    private func select(row: Int) {
        onSelect?(row == 0 ? nil : filtered[row - 1].id)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dimmer.frame = bounds
        let width = min(bounds.width * 0.92, 520)
        // The empty message sits under "None" and counts toward the height: sized by rows alone,
        // the card ended at "None" and cut the message off (seen rendering ios-128).
        let message: CGFloat = emptyLabel.isHidden ? 0 : 52
        let wanted = 106 + CGFloat(1 + filtered.count) * TestCasePickerView.rowHeight + message + 12
        let height = min(wanted, min(560, bounds.height - safeAreaInsets.top - safeAreaInsets.bottom - 40))
        card.frame = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2, width: width, height: height)
        let inner = width - 32
        closeButton.frame = CGRect(x: width - 16 - 32, y: 10, width: 32, height: 32)
        titleLabel.frame = CGRect(x: 16, y: 12, width: inner - 36, height: 20)
        subtitle.frame = CGRect(x: 16, y: 32, width: inner - 36, height: 16)
        searchField.frame = CGRect(x: 16, y: 60, width: inner, height: 36)
        table.frame = CGRect(x: 8, y: 106, width: width - 16, height: max(0, height - 106 - 8))
        emptyLabel.frame = CGRect(
            x: 16, y: 106 + TestCasePickerView.rowHeight + 8, width: inner, height: 36
        )
    }

    // MARK: - Test seams

    var subtitleForTesting: String? { subtitle.text }
    var visibleCaseIdsForTesting: [String] { filtered.map(\.id) }
    var isEmptyMessageVisibleForTesting: Bool { !emptyLabel.isHidden }
    var emptyMessageForTesting: String? { emptyLabel.text }
    /// Whether the message lies inside the card, where it can be seen.
    var isEmptyMessageInsideCardForTesting: Bool {
        layoutIfNeeded()
        return card.bounds.contains(emptyLabel.frame)
    }
    func searchForTesting(_ text: String) {
        searchField.text = text
        refresh()
    }
    /// The rendered row, as the table builds it: 0 is "None".
    func rowForTesting(_ row: Int) -> TestCaseCell? {
        tableView(table, cellForRowAt: IndexPath(row: row, section: 0)) as? TestCaseCell
    }
    func selectRowForTesting(_ row: Int) { select(row: row) }
    func simulateCloseForTesting() { handleClose() }
}

/// One row of the picker: the case's id, RUNNING if it is the one the desktop is on, its title,
/// and a tick on the one linked.
final class TestCaseCell: UITableViewCell {

    static let reuseId = "TestCaseCell"

    private let idLabel = UILabel()
    private let runningTag = UILabel()
    private let titleLabel = UILabel()
    private let tick = UIImageView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.layer.cornerRadius = OverlayTheme.Radius.small
        idLabel.font = .overlayMono(ofSize: 10, weight: .semibold)
        runningTag.text = "RUNNING"
        runningTag.font = .overlayMono(ofSize: 8, weight: .bold)
        runningTag.textAlignment = .center
        runningTag.layer.cornerRadius = 4
        runningTag.clipsToBounds = true
        titleLabel.lineBreakMode = .byTruncatingTail
        tick.image = OverlayGlyph.tick.image(size: CGSize(width: 14, height: 14))
        tick.contentMode = .center
        [idLabel, runningTag, titleLabel, tick].forEach(contentView.addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    /// - Parameter id: `nil` for the "None" row, whose second line is `detail`.
    func configure(
        id: String?, title: String, detail: String?, isRunning: Bool, isSelected: Bool, theme: OverlayTheme
    ) {
        if let id = id {
            idLabel.text = id
            titleLabel.text = title
            titleLabel.font = .overlay(ofSize: 13, weight: isSelected ? .semibold : .regular)
        } else {
            idLabel.text = title
            titleLabel.text = detail
            titleLabel.font = .overlay(ofSize: 11)
        }
        idLabel.textColor = id == nil ? theme.foreground.uiColor : theme.muted.uiColor
        runningTag.isHidden = !isRunning
        runningTag.textColor = theme.success.uiColor
        runningTag.backgroundColor = theme.success.withAlpha(0.15).uiColor
        titleLabel.textColor = isSelected && id != nil ? theme.accent.uiColor
            : (id == nil ? theme.muted.uiColor : theme.foreground.uiColor)
        tick.isHidden = !isSelected
        tick.tintColor = theme.accent.uiColor
        contentView.backgroundColor = isSelected ? theme.accent.withAlpha(0.12).uiColor : .clear
        accessibilityLabel = [idLabel.text, isRunning ? "running" : nil, titleLabel.text]
            .compactMap { $0 }.joined(separator: ", ")
        accessibilityTraits = isSelected ? [.button, .selected] : .button
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.frame = bounds.insetBy(dx: 0, dy: 2)
        let width = contentView.bounds.width
        tick.frame = CGRect(x: width - 30, y: (contentView.bounds.height - 20) / 2, width: 20, height: 20)
        let textWidth = max(0, tick.frame.minX - 8 - 10)
        let idWidth = min(ceil(idLabel.intrinsicContentSize.width), textWidth)
        idLabel.frame = CGRect(x: 10, y: 6, width: idWidth, height: 16)
        runningTag.frame = CGRect(
            x: idLabel.frame.maxX + 6, y: 7, width: ceil(runningTag.intrinsicContentSize.width) + 8, height: 14
        )
        titleLabel.frame = CGRect(x: 10, y: 24, width: textWidth, height: 18)
    }

    // MARK: - Test seams

    var idTextForTesting: String? { idLabel.text }
    var titleTextForTesting: String? { titleLabel.text }
    var isRunningTagVisibleForTesting: Bool { !runningTag.isHidden }
    var isTickVisibleForTesting: Bool { !tick.isHidden }
}

#endif

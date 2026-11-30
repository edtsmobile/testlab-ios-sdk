#if canImport(UIKit)
import UIKit

/// One collapsible diagnostics section on the bug-report screen (ios-076).
///
/// Android's modal carries three — user actions, network calls, app logs — and they are
/// **collapsed by default**, which is the point: a tester filing a bug is writing a title, not
/// reading a log. They exist so the report's context can be checked before it is attached, and so
/// nobody has to trust that it was captured.
///
/// The whole card is the control (ios-165): a tap on the title, the chevron, the empty space or the
/// open list toggles it. It used to be the title button alone, so the chevron the tester reaches
/// for did nothing. The subviews take no touches, so every tap lands on the card itself.
///
/// **Network and Logs show the dashboard's rows** (ios-178, Android `b3371d3`): the inspector's
/// `TrafficRowCell` and `LogRowCell`, and a tap on one opens that record's detail over the report.
/// The steps stay one line each, as on Android.
final class BugDiagnosticsAccordion: UIControl {

    private static let headerHeight: CGFloat = 36
    private static let lineHeight: CGFloat = 16
    /// Enough to see the shape of the list; the whole window still goes into the report.
    private static let visibleLines = 8
    /// The inspector's row heights, so a row reads as the one the tester knows.
    static let requestRowHeight: CGFloat = 62
    static let logRowHeight: CGFloat = 72

    private let header = UILabel()
    private let chevron = UIImageView()
    private let body = UILabel()
    private let rowsTable = UITableView(frame: .zero, style: .plain)

    private let sectionTitle: String
    private let emptyLine: String
    private var lines: [String] = []
    private var requests: [TrafficRequest] = []
    private var logs: [AppLogEvent] = []
    private enum Mode { case lines, requests, logs }
    private var mode: Mode = .lines
    private var theme: OverlayTheme
    private(set) var isExpanded = false

    /// A row was tapped (ios-178). The screen resolves the action and opens the detail.
    var onSelectRequest: ((TrafficRequest) -> Void)?
    var onSelectLog: ((AppLogEvent) -> Void)?

    init(title: String, emptyLine: String, theme: OverlayTheme) {
        self.sectionTitle = title
        self.emptyLine = emptyLine
        self.theme = theme
        super.init(frame: .zero)
        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1
        clipsToBounds = true

        header.font = .overlay(ofSize: 12, weight: .semibold)
        addSubview(header)

        chevron.contentMode = .center
        addSubview(chevron)

        body.font = UIFont.overlayMono(ofSize: 10, weight: .regular)
        body.numberOfLines = 0
        body.isHidden = true
        addSubview(body)

        rowsTable.register(TrafficRowCell.self, forCellReuseIdentifier: TrafficRowCell.reuseId)
        rowsTable.register(LogRowCell.self, forCellReuseIdentifier: LogRowCell.reuseId)
        rowsTable.dataSource = self
        rowsTable.delegate = self
        rowsTable.isScrollEnabled = false
        rowsTable.separatorStyle = .none
        rowsTable.backgroundColor = .clear
        rowsTable.isHidden = true
        addSubview(rowsTable)

        [header, chevron, body].forEach { $0.isUserInteractionEnabled = false }
        addTarget(self, action: #selector(toggle), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityTraits = .button

        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func setLines(_ lines: [String]) {
        self.lines = lines
        mode = .lines
        refresh()
    }

    func setRequests(_ requests: [TrafficRequest]) {
        self.requests = requests
        mode = .requests
        rowsTable.reloadData()
        refresh()
    }

    func setLogs(_ logs: [AppLogEvent]) {
        self.logs = logs
        mode = .logs
        rowsTable.reloadData()
        refresh()
    }

    private var count: Int {
        switch mode {
        case .lines: return lines.count
        case .requests: return requests.count
        case .logs: return logs.count
        }
    }

    private var hasRows: Bool { mode != .lines && count > 0 }

    /// A tap on a row is the row's, not the card's: only the rows' table takes touches there.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if !rowsTable.isHidden, rowsTable.frame.contains(point) {
            return rowsTable.hitTest(convert(point, to: rowsTable), with: event)
        }
        return super.hitTest(point, with: event)
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.surface.uiColor
        layer.borderColor = theme.border.uiColor.cgColor
        header.textColor = theme.foreground.uiColor
        body.textColor = theme.muted.uiColor
        chevron.tintColor = theme.muted.uiColor
        rowsTable.reloadData()
        refresh()
    }

    private func refresh() {
        header.text = "\(sectionTitle.uppercased())  (\(count))"
        accessibilityLabel = header.text
        let glyph: OverlayGlyph = isExpanded ? .chevronUp : .chevronDown
        chevron.image = glyph.image(size: CGSize(width: 12, height: 12))
        // The empty line reads as a fact about the capture, not as a section that failed to load —
        // the ios-051 rule, in this screen's own voice.
        body.text = count == 0
            ? emptyLine
            : lines.suffix(BugDiagnosticsAccordion.visibleLines).joined(separator: "\n")
        body.isHidden = !isExpanded || hasRows
        rowsTable.isHidden = !isExpanded || !hasRows
        accessibilityValue = isExpanded && !hasRows ? body.text : nil
        setNeedsLayout()
    }

    @objc private func toggle() {
        isExpanded.toggle()
        refresh()
        // The screen owns the scroll height, so it has to relayout when a section changes size.
        // Walked up rather than held as a delegate: the accordion does not need to know which
        // screen it is on, only that something above it decides how tall it may be.
        var ancestor = superview
        while let view = ancestor {
            view.setNeedsLayout()
            ancestor = view.superview
        }
    }

    /// A press dims the card, as the title button used to, so the tester sees the tap land.
    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard isExpanded else { return BugDiagnosticsAccordion.headerHeight }
        if hasRows { return BugDiagnosticsAccordion.headerHeight + rowsHeight + 6 }
        let shown = lines.isEmpty ? 1 : min(lines.count, BugDiagnosticsAccordion.visibleLines)
        return BugDiagnosticsAccordion.headerHeight
            + CGFloat(shown) * BugDiagnosticsAccordion.lineHeight + 12
    }

    /// Every row: the window is what gets filed, and Android lists it whole.
    private var rowsHeight: CGFloat {
        switch mode {
        case .lines: return 0
        case .requests: return CGFloat(requests.count) * BugDiagnosticsAccordion.requestRowHeight
        case .logs: return CGFloat(logs.count) * BugDiagnosticsAccordion.logRowHeight
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        rowsTable.frame = CGRect(
            x: 0, y: BugDiagnosticsAccordion.headerHeight, width: bounds.width, height: rowsHeight
        )
        header.frame = CGRect(
            x: 10, y: 0, width: max(0, bounds.width - 40), height: BugDiagnosticsAccordion.headerHeight
        )
        chevron.frame = CGRect(
            x: bounds.width - 28, y: 0, width: 20, height: BugDiagnosticsAccordion.headerHeight
        )
        body.frame = CGRect(
            x: 10, y: BugDiagnosticsAccordion.headerHeight,
            width: max(0, bounds.width - 20),
            height: max(0, bounds.height - BugDiagnosticsAccordion.headerHeight - 6)
        )
    }

    // MARK: - Test seams

    var titleForTesting: String? { header.text }
    /// Where a tap at `point` (in the card's own space) lands: the card itself, wherever it is.
    func tapTargetForTesting(at point: CGPoint) -> UIView? { hitTest(point, with: nil) }
    var isBodyVisibleForTesting: Bool { !body.isHidden }
    var bodyTextForTesting: String? { body.text }
    func simulateToggleForTesting() { toggle() }
    var rowCountForTesting: Int { rowsTable.isHidden ? 0 : rowsTable.numberOfRows(inSection: 0) }
    func simulateRowTapForTesting(_ row: Int) {
        tableView(rowsTable, didSelectRowAt: IndexPath(row: row, section: 0))
    }
    func rowCellForTesting(_ row: Int) -> UITableViewCell {
        tableView(rowsTable, cellForRowAt: IndexPath(row: row, section: 0))
    }
}

extension BugDiagnosticsAccordion: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        mode == .lines ? 0 : count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if mode == .requests {
            let cell = tableView.dequeueReusableCell(
                withIdentifier: TrafficRowCell.reuseId, for: indexPath
            ) as! TrafficRowCell
            if requests.indices.contains(indexPath.row) {
                cell.configure(with: requests[indexPath.row], theme: theme)
            }
            return cell
        }
        let cell = tableView.dequeueReusableCell(
            withIdentifier: LogRowCell.reuseId, for: indexPath
        ) as! LogRowCell
        if logs.indices.contains(indexPath.row) {
            cell.configure(with: logs[indexPath.row], theme: theme)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        mode == .requests ? BugDiagnosticsAccordion.requestRowHeight : BugDiagnosticsAccordion.logRowHeight
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        switch mode {
        case .requests where requests.indices.contains(indexPath.row):
            onSelectRequest?(requests[indexPath.row])
        case .logs where logs.indices.contains(indexPath.row):
            onSelectLog?(logs[indexPath.row])
        default:
            break
        }
    }
}

/// One attached capture on the bug-report screen — a thumbnail, its screen and its size, and a
/// ✕ to take it off the report.
///
/// **Removable since ios-114.** This row was read-only on purpose, with removal left to the
/// selection screen (ios-093) so there would be one place to detach. That stopped covering
/// everything once a report could hold captures the library picker cannot show: an import
/// (ios-104) or the speed dial's auto-evidence screenshot (ios-114). Android has a ✕ on every
/// attached card, and `3e93455` makes the auto cards removable one by one. Both paths edit the
/// same `attachments`, and the picker pre-checks from it each time it opens, so they cannot
/// disagree about what is attached.
final class BugAttachmentRow: UIView {

    static let height: CGFloat = 52

    private let thumbnail = UIImageView()
    private let label = UILabel()
    /// Android's `⚡ AUTO SHOT` tag, so a tester can tell which evidence the SDK added itself.
    private let autoBadge = UILabel()
    private let removeButton = UIButton(type: .custom)
    /// Over a recording's thumbnail (ios-127), as in the library (ios-126).
    private let playBadge = UIImageView()
    private let isAutoEvidence: Bool

    var onRemove: (() -> Void)?
    /// A tap anywhere but the ✕ (ios-137, Android's tap-to-preview on the attached card).
    var onPreview: (() -> Void)?

    init(capture: ScreenCapture, theme: OverlayTheme) {
        isAutoEvidence = capture.source == .autoEvidence
        super.init(frame: .zero)
        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1
        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = OverlayTheme.Radius.small
        // A recording's picture is its first frame (ios-126), as everywhere a capture is shown.
        CaptureThumbnail.load(capture, into: thumbnail)
        label.font = .overlay(ofSize: 11)
        label.lineBreakMode = .byTruncatingTail
        label.text = ([capture.screenContext]
            + (capture.type == .recording ? [CaptureThumbnail.duration(capture)] : [])
            + [CaptureLibraryView.bytes(capture.byteSize)]
        ).joined(separator: " · ")

        // Android's `⚡ AUTO VIDEO` / `⚡ AUTO SHOT`: which kind of automatic evidence this is.
        autoBadge.text = capture.type == .recording ? "AUTO VIDEO" : "AUTO"
        autoBadge.font = .overlayMono(ofSize: 9, weight: .bold)
        autoBadge.textAlignment = .center
        autoBadge.layer.cornerRadius = OverlayTheme.Radius.small
        autoBadge.clipsToBounds = true
        autoBadge.isHidden = !isAutoEvidence
        autoBadge.accessibilityLabel = "Added automatically"

        removeButton.setImage(OverlayGlyph.close.image(size: CGSize(width: 10, height: 10)), for: .normal)
        removeButton.accessibilityLabel = "Remove attachment"
        removeButton.addTarget(self, action: #selector(handleRemove), for: .touchUpInside)

        playBadge.image = OverlayGlyph.play.image(size: CGSize(width: 12, height: 12))
        playBadge.tintColor = .white
        playBadge.contentMode = .scaleAspectFit
        playBadge.isHidden = capture.type != .recording
        [thumbnail, playBadge, autoBadge, label, removeButton].forEach(addSubview)
        // The ✕ is a button, so its own touch still wins over this.
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handlePreview)))
        label.accessibilityHint = capture.type == .recording ? "Plays the video" : "Opens the picture"
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        backgroundColor = theme.surface.uiColor
        layer.borderColor = theme.border.uiColor.cgColor
        thumbnail.backgroundColor = theme.surfaceRaised.uiColor
        label.textColor = theme.foreground.uiColor
        autoBadge.backgroundColor = theme.accent.uiColor
        autoBadge.textColor = theme.textOnAccent.uiColor
        removeButton.tintColor = theme.muted.uiColor
    }

    @objc private func handleRemove() { onRemove?() }
    @objc private func handlePreview() { onPreview?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        thumbnail.frame = CGRect(x: 8, y: 8, width: 26, height: 36)
        playBadge.frame = CGRect(x: thumbnail.frame.midX - 6, y: thumbnail.frame.midY - 6, width: 12, height: 12)
        // 32 pt target around a 10 pt glyph, as the crash row's delete (ios-115).
        removeButton.frame = CGRect(x: bounds.width - 6 - 32, y: (bounds.height - 32) / 2, width: 32, height: 32)
        var textX = thumbnail.frame.maxX + 10
        if isAutoEvidence {
            let badgeWidth = ceil(autoBadge.intrinsicContentSize.width) + 10
            autoBadge.frame = CGRect(x: textX, y: (bounds.height - 16) / 2, width: badgeWidth, height: 16)
            textX = autoBadge.frame.maxX + 8
        }
        label.frame = CGRect(
            x: textX, y: 0, width: max(0, removeButton.frame.minX - 4 - textX), height: bounds.height
        )
    }

    // MARK: - Test seams

    var isAutoBadgeVisibleForTesting: Bool { !autoBadge.isHidden }
    var thumbnailImageForTesting: UIImage? { thumbnail.image }
    var autoBadgeTextForTesting: String? { autoBadge.text }
    var isPlayBadgeVisibleForTesting: Bool { !playBadge.isHidden }
    var labelFrameForTesting: CGRect { label.frame }
    var removeFrameForTesting: CGRect { removeButton.frame }
    func simulatePreviewForTesting() { handlePreview() }
    func simulateRemoveForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: removeButton)
    }
}

/// The AUTO VIDEO card while the last seconds compile (ios-127): a spinner where the thumbnail
/// will be, and what is happening, as Android's placeholder card does.
final class PendingVideoRow: UIView {

    private let box = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let badge = UILabel()
    private let label = UILabel()

    init(theme: OverlayTheme) {
        super.init(frame: .zero)
        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1
        box.layer.cornerRadius = OverlayTheme.Radius.small
        spinner.startAnimating()
        badge.text = "AUTO"
        badge.font = .overlayMono(ofSize: 9, weight: .bold)
        badge.textAlignment = .center
        badge.layer.cornerRadius = OverlayTheme.Radius.small
        badge.clipsToBounds = true
        label.text = "Saving the last seconds…"
        label.font = .overlay(ofSize: 11)
        box.addSubview(spinner)
        [box, badge, label].forEach(addSubview)
        backgroundColor = theme.surface.uiColor
        layer.borderColor = theme.border.uiColor.cgColor
        box.backgroundColor = theme.surfaceRaised.uiColor
        spinner.color = theme.muted.uiColor
        badge.backgroundColor = theme.accent.uiColor
        badge.textColor = theme.textOnAccent.uiColor
        label.textColor = theme.muted.uiColor
        accessibilityLabel = "Saving the last seconds before the bug"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    override func layoutSubviews() {
        super.layoutSubviews()
        box.frame = CGRect(x: 8, y: 8, width: 26, height: 36)
        spinner.center = CGPoint(x: box.bounds.midX, y: box.bounds.midY)
        let badgeWidth = ceil(badge.intrinsicContentSize.width) + 10
        badge.frame = CGRect(x: box.frame.maxX + 10, y: (bounds.height - 16) / 2, width: badgeWidth, height: 16)
        label.frame = CGRect(
            x: badge.frame.maxX + 8, y: 0, width: max(0, bounds.width - badge.frame.maxX - 16), height: bounds.height
        )
    }
}

#endif

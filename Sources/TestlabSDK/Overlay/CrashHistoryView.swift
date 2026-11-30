#if canImport(UIKit)
import UIKit

/// Crash history as a page of its own (ios-151): every retained crash, newest first, each
/// openable (FR-038a).
///
/// Full-screen in the overlay's own window, like `CaptureLibraryView`, and shaped like Android's
/// `CrashHistoryScreen`: a back chip, "Crash History" over "N RECORDED", and Clear all on the
/// right. It was a tray over the inspector (ios-119's `CrashHistorySheet`) until the owner asked
/// for the library's shape. A report opens over this page, so its back returns here.
///
/// Crash history is **durable** (FR-035c), so this list survives the restart that follows the
/// crash — which is the only moment it is ever useful.
final class CrashHistoryView: UIView {

    private let header = UIView()
    private let backButton = OverlayHeaderChip(kind: .back)
    private let title = UILabel()
    private let subtitle = UILabel()
    private let clearAllButton = UIButton(type: .custom)
    private let scroll = UIScrollView()
    private let list = UIView()
    private let emptyState = EmptyStateView(
        style: .illustrated(
            glyph: .warningOctagon,
            // Android's copy (`b80df5c`, `750d230`; ios-118), plus "after it reopens": a crash is
            // promoted on the **next** launch (ios-007), so a tester who just forced one would
            // otherwise read this screen as a capture failure.
            title: "No crashes: nice work",
            detail: "If the app crashes, you'll find what happened here after it reopens."
        ),
        theme: .devDark
    )

    private var rows: [CrashRow] = []
    private var theme: OverlayTheme
    private var crashes: [CrashReport]

    /// The back chip.
    var onClose: (() -> Void)?
    var onSelect: ((CrashReport) -> Void)?
    /// A row's delete. The controller asks first (ios-115) and calls `update(crashes:)` after.
    var onDelete: ((CrashReport) -> Void)?
    /// The header's "Clear all" (ios-119). The controller asks first and calls `update` after.
    var onClearAll: (() -> Void)?

    init(crashes: [CrashReport], theme: OverlayTheme) {
        self.crashes = crashes
        self.theme = theme
        super.init(frame: .zero)
        build()
        apply(theme: theme)
        rebuildRows()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private func build() {
        backButton.accessibilityLabel = "Back from crash history"
        backButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

        title.text = "Crash History"
        title.font = .overlay(ofSize: 16, weight: .bold)
        subtitle.font = UIFont.overlayMono(ofSize: 11, weight: .regular)

        // Android's `CLEAR ALL`: labelled, not a bare trash icon, because every row carries a
        // trash icon of its own (ios-115) and the two must not be confused. Hidden when the list is
        // empty, as Android's is, so it is never a control with nothing to act on (FR-050b).
        clearAllButton.setImage(
            OverlayGlyph.trash.image(size: CGSize(width: 12, height: 12)), for: .normal
        )
        clearAllButton.setTitle("Clear all", for: .normal)
        clearAllButton.titleLabel?.font = .overlay(ofSize: 12, weight: .semibold)
        clearAllButton.accessibilityLabel = "Clear all crashes"
        clearAllButton.layer.cornerRadius = OverlayTheme.Radius.medium
        clearAllButton.layer.borderWidth = 1
        clearAllButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 14)
        clearAllButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: -4)
        clearAllButton.addTarget(self, action: #selector(handleClearAll), for: .touchUpInside)

        [backButton, title, subtitle, clearAllButton].forEach(header.addSubview)

        emptyState.isHidden = true
        scroll.alwaysBounceVertical = true
        scroll.addSubview(list)
        [scroll, emptyState, header].forEach(addSubview)
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.background.uiColor
        header.backgroundColor = theme.surface.uiColor
        backButton.apply(theme: theme)
        title.textColor = theme.foreground.uiColor
        subtitle.textColor = theme.muted.uiColor
        clearAllButton.tintColor = theme.danger.uiColor
        clearAllButton.setTitleColor(theme.danger.uiColor, for: .normal)
        clearAllButton.backgroundColor = theme.danger.withAlpha(0.06).uiColor
        clearAllButton.layer.borderColor = theme.danger.withAlpha(0.5).uiColor.cgColor
        emptyState.apply(theme: theme)
        rows.forEach { $0.apply(theme: theme) }
    }

    // MARK: - Rows

    /// Rebuilt rather than reloaded in place: the list holds at most `CrashHistory.maxReports`
    /// rows, and a diffing path here would be more code than the thing it optimises — the same
    /// call `SessionHistorySheet` makes.
    private func rebuildRows() {
        rows.forEach { $0.removeFromSuperview() }
        rows = crashes.map { crash in
            let row = CrashRow(crash: crash, theme: theme)
            row.onSelect = { [weak self] in self?.onSelect?(crash) }
            row.onDelete = { [weak self] in self?.onDelete?(crash) }
            list.addSubview(row)
            return row
        }
        // Android's "N RECORDED".
        subtitle.text = "\(crashes.count) RECORDED"
        emptyState.isHidden = !crashes.isEmpty
        clearAllButton.isHidden = crashes.isEmpty
        setNeedsLayout()
    }

    /// After a delete or a clear.
    func update(crashes: [CrashReport]) {
        self.crashes = crashes
        rebuildRows()
    }

    @objc private func handleClose() { onClose?() }
    @objc private func handleClearAll() { onClearAll?() }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let top = safeAreaInsets.top
        let side: CGFloat = 16
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top + 56)
        backButton.layout(leadingIn: bounds, x: 8, y: top + 12)

        let clearWidth = ceil(clearAllButton.sizeThatFits(CGSize(width: 200, height: 30)).width)
        clearAllButton.frame = CGRect(
            x: bounds.width - 12 - clearWidth, y: top + 13, width: clearWidth, height: 30
        )
        let textX = backButton.frame.maxX + 6
        let textEnd = clearAllButton.isHidden ? bounds.width - 12 : clearAllButton.frame.minX
        let textWidth = max(0, textEnd - 8 - textX)
        title.frame = CGRect(x: textX, y: top + 10, width: textWidth, height: 20)
        subtitle.frame = CGRect(x: textX, y: top + 32, width: textWidth, height: 14)

        scroll.frame = CGRect(
            x: 0, y: header.frame.maxY, width: bounds.width,
            height: max(0, bounds.height - header.frame.maxY)
        )
        emptyState.frame = scroll.frame.insetBy(dx: side, dy: 24)

        var y: CGFloat = 12
        for row in rows {
            row.frame = CGRect(x: side, y: y, width: bounds.width - side * 2, height: CrashRow.height)
            y = row.frame.maxY + 6
        }
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: y + 6 + safeAreaInsets.bottom)
        scroll.contentSize = list.frame.size
    }

    // MARK: - Test seams

    /// The shared header chip (ios-091), so a test can compare it against the other screens'.
    var headerChipForTesting: OverlayHeaderChip? { backButton }

    var rowCountForTesting: Int { rows.count }
    var rowTitlesForTesting: [String] { rows.map { $0.titleTextForTesting } }
    var rowSubtitlesForTesting: [String] { rows.map { $0.subtitleTextForTesting } }
    var subtitleForTesting: String? { subtitle.text }
    var emptyMessageForTesting: String? { emptyState.isHidden ? nil : emptyState.messageForTesting }
    var isClearAllOfferedForTesting: Bool { !clearAllButton.isHidden }
    var clearAllFrameForTesting: CGRect { clearAllButton.frame }
    var backFrameForTesting: CGRect { backButton.frame }
    var titleFrameForTesting: CGRect { title.frame }
    var headerFrameForTesting: CGRect { header.frame }
    func simulateClearAllForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: clearAllButton)
    }
    func simulateBackForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: backButton)
    }
    func simulateSelectForTesting(_ index: Int) { rows[index].simulateSelectForTesting() }
    func simulateDeleteForTesting(_ index: Int) { rows[index].simulateDeleteForTesting() }
}

/// One crash in the list — the design's `ch-entry`: a danger-tinted mark, the exception type, and
/// when it happened with how much activity was captured around it.
final class CrashRow: UIControl {

    static let height: CGFloat = 52

    private let iconBox = UIView()
    private let icon = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let deleteButton = UIButton(type: .custom)
    private let chevron = UIImageView()

    var onSelect: (() -> Void)?
    var onDelete: (() -> Void)?

    init(crash: CrashReport, theme: OverlayTheme) {
        super.init(frame: .zero)

        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1
        addTarget(self, action: #selector(handleSelect), for: .touchUpInside)

        iconBox.layer.cornerRadius = 8
        icon.contentMode = .scaleAspectFit
        icon.image = OverlayGlyph.bolt.image(size: CGSize(width: 14, height: 14))
        iconBox.addSubview(icon)

        // The exception type verbatim. A signal crash carries a signal name (`SIGTRAP`, `SIGSEGV`)
        // rather than an `NSException` type — that is what the crash actually was, and rewriting
        // it into something more exception-shaped would be inventing a cause (ios-007).
        titleLabel.text = crash.exceptionType
        titleLabel.font = .overlay(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.text = CrashRow.subtitle(for: crash)
        subtitleLabel.font = .overlay(ofSize: 11)

        // The design's `M3 1l4 4-4 4` disclosure arrow, borrowed from the detail header's chevron
        // and flipped — there is no separate right-chevron glyph and no reason for one.
        chevron.contentMode = .scaleAspectFit
        chevron.image = OverlayGlyph.chevronLeft.image(size: CGSize(width: 10, height: 10))
        chevron.transform = CGAffineTransform(scaleX: -1, y: 1)

        // Android's `CrashReportRow` puts a delete icon on the row itself (ios-115), so a tester
        // clearing out old crashes need not open each one first. Its own control, so a tap on it
        // never also opens the report.
        deleteButton.setImage(
            OverlayGlyph.trash.image(size: CGSize(width: 14, height: 14)), for: .normal
        )
        deleteButton.accessibilityLabel = "Delete crash"
        deleteButton.addTarget(self, action: #selector(handleDelete), for: .touchUpInside)

        [iconBox, titleLabel, subtitleLabel, deleteButton, chevron].forEach(addSubview)
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    /// When it happened, and how much activity came with it.
    ///
    /// **Requests, not phase events.** The window holds several `APILogEvent`s per call, so
    /// counting the array would promise a tester more rows than the report's Network tab shows —
    /// the units rule the clear confirmation was fixed for at ios-009.
    static func subtitle(for crash: CrashReport, now: Date = Date()) -> String {
        let requests = RequestFolder.fold(crash.logWindow.apiLogEvents).count
        let logs = crash.logWindow.appLogEvents.count
        return "\(SessionRow.startedText(for: crash.crashedAt, now: now)) · "
            + "\(requests) net · \(logs) logs"
    }

    func apply(theme: OverlayTheme) {
        backgroundColor = theme.surface.uiColor
        layer.borderColor = theme.border.uiColor.cgColor
        iconBox.backgroundColor = theme.danger.withAlpha(0.1).uiColor
        icon.tintColor = theme.danger.uiColor
        titleLabel.textColor = theme.foreground.uiColor
        subtitleLabel.textColor = theme.muted.uiColor
        chevron.tintColor = theme.muted.uiColor
        deleteButton.tintColor = theme.danger.uiColor
    }

    @objc private func handleSelect() { onSelect?() }
    @objc private func handleDelete() { onDelete?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 12
        iconBox.frame = CGRect(x: inset, y: (bounds.height - 32) / 2, width: 32, height: 32)
        icon.frame = iconBox.bounds.insetBy(dx: 9, dy: 9)
        chevron.frame = CGRect(x: bounds.width - inset - 10, y: (bounds.height - 10) / 2, width: 10, height: 10)
        // 32 pt square: the icon is small, the target is not.
        deleteButton.frame = CGRect(
            x: chevron.frame.minX - 6 - 32, y: (bounds.height - 32) / 2, width: 32, height: 32
        )

        let textX = iconBox.frame.maxX + 10
        let textWidth = max(0, deleteButton.frame.minX - 4 - textX)
        titleLabel.frame = CGRect(x: textX, y: 9, width: textWidth, height: 17)
        subtitleLabel.frame = CGRect(x: textX, y: 27, width: textWidth, height: 15)
    }

    // MARK: - Test seams

    var titleTextForTesting: String { titleLabel.text ?? "" }
    var subtitleTextForTesting: String { subtitleLabel.text ?? "" }
    func simulateSelectForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: self)
    }
    func simulateDeleteForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: deleteButton)
    }
    var deleteButtonFrameForTesting: CGRect { deleteButton.frame }
    var titleFrameForTesting: CGRect { titleLabel.frame }
}

#endif

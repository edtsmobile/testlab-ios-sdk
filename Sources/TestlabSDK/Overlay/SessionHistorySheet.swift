#if canImport(UIKit)
import UIKit

/// The design's `session-history-sheet`: every session, newest first, each openable, renameable and
/// — unless it is the live one — deletable (FR-027d).
///
/// Presented in the overlay's own window over the inspector, the same way
/// `InspectorSortFilterSheet` is, and for the same reason (FR-049b).
final class SessionHistorySheet: TrayContainerView {

    private let title = UILabel()
    private let closeButton = OverlayHeaderChip(kind: .close)
    private let scroll = UIScrollView()
    private let list = UIView()
    /// The message form, not the illustrated one: Android's `SessionHistoryTab` is a plain mono
    /// line, and unlike the capture library this screen is never *actionable* — a second session
    /// arrives by relaunching, not by pressing anything here (ios-051).
    private let emptyState = EmptyStateView(style: .message(""), theme: .devDark)
    /// Says the history is full, before anything is lost (ios-058), and from two sessions before
    /// that, that it is filling up (ios-095, Android's `SessionStorageWarningRow`).
    private let capacityNotice = UILabel()

    /// Where the archive stands against the cap. Android warns from `limit - 2`, in its tertiary
    /// colour, and turns red once it is over. iOS refuses to archive at the cap rather than going
    /// over it (ios-058), so its red state is "full", saying so in iOS's own words.
    enum Capacity: Equatable {
        case roomy
        /// Within two of the cap, not at it: Android's "Storage warning" line, verbatim.
        case filling
        case full
    }

    static func capacity(archived: Int, maxSessions: Int) -> Capacity {
        if archived >= maxSessions { return .full }
        if archived >= maxSessions - 2 { return .filling }
        return .roomy
    }

    private var rows: [SessionRow] = []
    private var theme: OverlayTheme

    private var sessions: [RecordedSession]
    private let currentId: UUID
    /// Which session is on screen behind this sheet — the live one, or the archive being replayed.
    private var viewingId: UUID
    /// The cap this history was built with (ios-059). Passed in rather than read from a static:
    /// the notice below prints it, and a number that disagreed with the store's would be a lie in
    /// the one place a tester goes to find out why archiving stopped.
    private let maxSessions: Int

    /// Open a session. The live one means "leave read-only mode".
    var onSelect: ((RecordedSession) -> Void)?
    var onRename: ((RecordedSession) -> Void)?
    var onDelete: ((RecordedSession) -> Void)?

    init(
        sessions: [RecordedSession],
        currentId: UUID,
        viewingId: UUID,
        maxSessions: Int = TestlabSDKConfig.defaultMaxSessions,
        theme: OverlayTheme
    ) {
        self.sessions = sessions
        self.currentId = currentId
        self.viewingId = viewingId
        self.maxSessions = maxSessions
        self.theme = theme
        super.init(frame: .zero)
        build()
        apply(theme: theme)
        rebuildRows()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private func build() {
        contentView.clipsToBounds = true

        title.text = "Session History"
        title.font = .overlay(ofSize: 15, weight: .semibold)

        // The chip's default is "Close"; a screen that can say *what* it closes should
        // (ios-091 briefly lost these in the extraction).
        closeButton.accessibilityLabel = "Close session history"
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

        // "No sessions yet" is Android's line, and it would be wrong here: there is always at
        // least the current session. What this screen is empty *of* is **past** ones.
        emptyState.apply(style: .message(
            "Only this session so far. Past sessions appear here once the app has been "
                + "backgrounded."
        ))
        emptyState.isHidden = true

        // Above the list, not under it — the reasoning ios-042 settled for the log buffers'
        // eviction strip. This one says the opposite thing, though: not "records were dropped"
        // but "nothing more will be kept until you act", which is a warning that is only useful
        // before the tester walks away and runs another session.
        capacityNotice.numberOfLines = 0
        capacityNotice.textAlignment = .center
        capacityNotice.font = UIFont.overlayMono(ofSize: 10, weight: .regular)
        capacityNotice.layer.cornerRadius = OverlayTheme.Radius.medium
        capacityNotice.layer.borderWidth = 1
        capacityNotice.isHidden = true
        contentView.addSubview(capacityNotice)

        scroll.addSubview(list)
        [title, closeButton, scroll, emptyState].forEach(contentView.addSubview)
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        applyTrayTheme(theme)
        title.textColor = theme.foreground.uiColor
        closeButton.apply(theme: theme)
        emptyState.apply(theme: theme)
        capacityNotice.backgroundColor = theme.surface.uiColor
        applyCapacityColour()
        rows.forEach { $0.apply(theme: theme) }
    }

    // MARK: - Rows

    /// Rebuilt rather than reloaded in place: the list is at most `maxSessions + 1`
    /// rows, and a diffing path here would be more code than the thing it optimises.
    private func rebuildRows() {
        rows.forEach { $0.removeFromSuperview() }
        rows = sessions.map { session in
            let row = SessionRow(
                session: session,
                isLive: session.sessionId == currentId,
                isViewing: session.sessionId == viewingId,
                theme: theme
            )
            row.onSelect = { [weak self] in self?.onSelect?(session) }
            row.onRename = { [weak self] in self?.onRename?(session) }
            row.onDelete = { [weak self] in self?.onDelete?(session) }
            list.addSubview(row)
            return row
        }
        // The live session is always in the list, so "empty" means there is nothing *else* — worth
        // saying, because a tester who has never backgrounded the app would otherwise read the
        // single row as a bug.
        emptyState.isHidden = sessions.count > 1

        // Counts the **archived** sessions against the cap. The live one is in this list but is
        // not archived yet and cannot be evicted, so including it would announce a full history
        // one session early.
        let archived = sessions.filter { $0.sessionId != currentId }.count
        capacity = SessionHistorySheet.capacity(archived: archived, maxSessions: maxSessions)
        switch capacity {
        case .roomy:
            capacityNotice.isHidden = true
        case .filling:
            capacityNotice.isHidden = false
            capacityNotice.text = "Storage warning: \(archived)/\(maxSessions) sessions used."
        case .full:
            capacityNotice.isHidden = false
            capacityNotice.text = "History is full: \(archived) of \(maxSessions). "
                + "New sessions are not archived until you delete one. Nothing here is deleted "
                + "automatically."
        }
        applyCapacityColour()
        setNeedsLayout()
    }

    private var capacity: Capacity = .roomy

    /// Warn while filling, danger once full: Android's tertiary and error.
    private func applyCapacityColour() {
        let colour = capacity == .full ? theme.danger : theme.warn
        capacityNotice.textColor = colour.uiColor
        capacityNotice.layer.borderColor = colour.withAlpha(0.4).uiColor.cgColor
    }

    /// Re-reads after a rename or delete, keeping the sheet open — the tester is usually tidying
    /// several at once.
    func update(sessions: [RecordedSession], viewingId: UUID) {
        self.sessions = sessions
        self.viewingId = viewingId
        rebuildRows()
    }

    var capacityNoticeForTesting: String? {
        capacityNotice.isHidden ? nil : capacityNotice.text
    }
    var capacityForTesting: Capacity { capacity }
    var capacityNoticeColorForTesting: UIColor? { capacityNotice.isHidden ? nil : capacityNotice.textColor }
    var capacityNoticeFrameForTesting: CGRect {
        capacityNotice.isHidden ? .zero : capacityNotice.frame
    }
    var listTopForTesting: CGFloat { scroll.frame.minY }

    @objc private func handleClose() { onClose?() }

    // MARK: - Layout

    /// Where the notice or the list begins: 12 pt below the close chip (ios-142). It began at 56,
    /// the chip's own bottom edge, and the owner found the first row flush against it.
    static let listTop: CGFloat = 68

    /// Content-driven, with room for the capacity notice when ios-058 is showing one.
    override func panelHeight(forWidth width: CGFloat) -> CGFloat {
        let side: CGFloat = 16
        let listHeight = min(CGFloat(rows.count) * (SessionRow.height + 6), 280)
        let noticeWidth = width - side * 2
        let noticeHeight = capacityNotice.isHidden ? 0 : ceil(
            capacityNotice.sizeThatFits(CGSize(width: noticeWidth - 16, height: 200)).height
        ) + 12
        return SessionHistorySheet.listTop + 8 + noticeHeight + max(listHeight, emptyState.isHidden ? 0 : 72)
            + 12 + safeAreaInsets.bottom
    }

    override func layoutTrayContents() {
        let side: CGFloat = 16
        let rowHeight = SessionRow.height
        let noticeWidth = contentView.bounds.width - side * 2
        let noticeHeight = capacityNotice.isHidden ? 0 : ceil(
            capacityNotice.sizeThatFits(CGSize(width: noticeWidth - 16, height: 200)).height
        ) + 12
        let panelHeight = contentView.bounds.height
        let bounds = contentView.bounds

        title.frame = CGRect(x: side, y: 24, width: bounds.width - side * 2 - 40, height: 24)
        closeButton.layout(trailingIn: bounds, inset: side, y: 20)

        if !capacityNotice.isHidden {
            capacityNotice.frame = CGRect(
                x: side, y: SessionHistorySheet.listTop, width: noticeWidth, height: max(0, noticeHeight - 6)
            )
        }
        let listTop = SessionHistorySheet.listTop + noticeHeight
        scroll.frame = CGRect(
            x: 0, y: listTop, width: bounds.width,
            height: max(0, panelHeight - listTop - 12 - safeAreaInsets.bottom)
        )
        // Panel coordinates, like the rest of this layout — below the header and below the notice
        // when there is one, not below the top of the scroll view.
        emptyState.frame = CGRect(
            x: side, y: listTop + 14, width: bounds.width - side * 2, height: 64
        )

        var y: CGFloat = 0
        for row in rows {
            row.frame = CGRect(x: side, y: y, width: bounds.width - side * 2, height: rowHeight)
            y = row.frame.maxY + 6
        }
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: y)
        scroll.contentSize = list.frame.size
    }

    // MARK: - Test seams
    /// The shared header chip (ios-091), so a test can compare it against the other screens'.
    var headerChipForTesting: OverlayHeaderChip? { closeButton }


    var rowCountForTesting: Int { rows.count }
    var rowTitlesForTesting: [String] { rows.map { $0.titleTextForTesting } }
    var rowSubtitlesForTesting: [String] { rows.map { $0.subtitleTextForTesting } }
    func simulateSelectForTesting(_ index: Int) { rows[index].simulateSelectForTesting() }
    func simulateRenameForTesting(_ index: Int) { rows[index].simulateRenameForTesting() }
    func simulateDeleteForTesting(_ index: Int) { rows[index].simulateDeleteForTesting() }
    func deleteIsOfferedForTesting(_ index: Int) -> Bool { rows[index].deleteIsOfferedForTesting }
    func rowForTesting(_ index: Int) -> SessionRow { rows[index] }
}

/// One row of the history: name, when it started and how much it holds, plus Rename and — for an
/// archived session — Delete.
///
/// **Icons, as Android's `SessionRow` (ios-141):** a pencil in the accent colour and a trash in
/// danger, each a 32 pt target around a 14 pt glyph (Android's 30 dp `IconButton` and 14 dp icon;
/// 32 pt matches the crash row's delete, ios-115). The words moved to VoiceOver: "Rename session",
/// "Delete session".
final class SessionRow: UIView {

    static let height: CGFloat = 56
    /// The icon buttons' touch target (ios-141).
    static let buttonSize: CGFloat = 32

    private let info = UIControl()
    private let titleLabel = UILabel()
    /// Android's `CURRENT` pill beside the live session's name (ios-142).
    private let currentBadge = UILabel()
    private let subtitleLabel = UILabel()
    private let renameButton = UIButton(type: .custom)
    private let deleteButton = UIButton(type: .custom)

    private let isLive: Bool
    private let isViewing: Bool

    var onSelect: (() -> Void)?
    var onRename: (() -> Void)?
    var onDelete: (() -> Void)?

    init(session: RecordedSession, isLive: Bool, isViewing: Bool, theme: OverlayTheme) {
        self.isLive = isLive
        self.isViewing = isViewing
        super.init(frame: .zero)

        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1

        titleLabel.text = session.name
        titleLabel.font = .overlay(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

        // The live session's count would be a lie taken from the last archive, so it says what it
        // is instead. An archived one reports what its file actually holds.
        let started = SessionRow.startedText(for: session.startedAt)
        subtitleLabel.text = isLive
            ? "Started at \(started) · live"
            : "Started at \(started) · "
                + "\(session.recordCount) entr\(session.recordCount == 1 ? "y" : "ies")"
        subtitleLabel.font = .overlay(ofSize: 11)

        currentBadge.text = "CURRENT"
        currentBadge.font = .overlayMono(ofSize: 9, weight: .bold)
        currentBadge.textAlignment = .center
        currentBadge.layer.cornerRadius = 4
        currentBadge.clipsToBounds = true
        currentBadge.isHidden = !isLive
        currentBadge.accessibilityLabel = "Current session"

        info.addTarget(self, action: #selector(handleSelect), for: .touchUpInside)
        info.addSubview(titleLabel)
        info.addSubview(currentBadge)
        info.addSubview(subtitleLabel)

        renameButton.setImage(
            OverlayGlyph.pencil.image(size: CGSize(width: 14, height: 14))?.withRenderingMode(.alwaysTemplate),
            for: .normal
        )
        renameButton.accessibilityLabel = "Rename session"
        renameButton.addTarget(self, action: #selector(handleRename), for: .touchUpInside)
        deleteButton.setImage(
            OverlayGlyph.trash.image(size: CGSize(width: 14, height: 14))?.withRenderingMode(.alwaysTemplate),
            for: .normal
        )
        deleteButton.accessibilityLabel = "Delete session"
        deleteButton.addTarget(self, action: #selector(handleDelete), for: .touchUpInside)
        // The live session cannot be deleted — it is what capture is writing into. Absent rather
        // than disabled: there is no state in which it becomes available (FR-050b).
        deleteButton.isHidden = isLive


        [info, renameButton, deleteButton].forEach(addSubview)
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        backgroundColor = isViewing ? theme.surfaceRaised.uiColor : theme.surface.uiColor
        layer.borderColor = (isViewing ? theme.accent : theme.border).uiColor.cgColor
        titleLabel.textColor = theme.foreground.uiColor
        // Android's primary on primary at 12%.
        currentBadge.textColor = theme.accent.uiColor
        currentBadge.backgroundColor = theme.accent.withAlpha(0.12).uiColor
        subtitleLabel.textColor = theme.muted.uiColor
        // Android's primary and error: no fill behind them, as an `IconButton` has none.
        renameButton.tintColor = theme.accent.uiColor
        deleteButton.tintColor = theme.danger.uiColor
    }

    @objc private func handleSelect() { onSelect?() }
    @objc private func handleRename() { onRename?() }
    @objc private func handleDelete() { onDelete?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 12
        let target = SessionRow.buttonSize
        let deleteWidth: CGFloat = deleteButton.isHidden ? 0 : target

        deleteButton.frame = CGRect(
            x: bounds.width - 6 - deleteWidth, y: (bounds.height - target) / 2,
            width: deleteWidth, height: target
        )
        renameButton.frame = CGRect(
            x: (deleteButton.isHidden ? bounds.width - 6 : deleteButton.frame.minX) - target,
            y: (bounds.height - target) / 2, width: target, height: target
        )
        info.frame = CGRect(
            x: side, y: 0, width: max(0, renameButton.frame.minX - side - 8), height: bounds.height
        )
        // The name takes what the badge leaves, and truncates before the badge would be pushed off.
        let badgeWidth: CGFloat = currentBadge.isHidden ? 0 : ceil(currentBadge.intrinsicContentSize.width) + 10
        let nameRoom = max(0, info.bounds.width - (badgeWidth > 0 ? badgeWidth + 6 : 0))
        let nameWidth = min(ceil(titleLabel.intrinsicContentSize.width), nameRoom)
        titleLabel.frame = CGRect(x: 0, y: 10, width: nameWidth, height: 17)
        currentBadge.frame = CGRect(x: titleLabel.frame.maxX + 6, y: 11, width: badgeWidth, height: 15)
        subtitleLabel.frame = CGRect(x: 0, y: 29, width: info.bounds.width, height: 15)
    }

    /// Time alone for today's sessions, date and time for older ones.
    ///
    /// The design's list is all same-day and shows only a time; with archives kept across days,
    /// two rows reading "Started at 09:12:44" are indistinguishable. Found in a render.
    static func startedText(for date: Date, now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDate(date, inSameDayAs: now)
            ? "HH:mm:ss"
            : "d MMM HH:mm:ss"
        return formatter.string(from: date)
    }

    // MARK: - Test seams

    var titleTextForTesting: String { titleLabel.text ?? "" }
    var subtitleTextForTesting: String { subtitleLabel.text ?? "" }
    var deleteIsOfferedForTesting: Bool { !deleteButton.isHidden }
    /// ios-141 — what each button shows and says, and where it is.
    var renameButtonForTesting: UIButton { renameButton }
    var deleteButtonForTesting: UIButton { deleteButton }
    var infoFrameForTesting: CGRect { info.frame }
    var isCurrentBadgeVisibleForTesting: Bool { !currentBadge.isHidden }
    var currentBadgeFrameForTesting: CGRect { currentBadge.convert(currentBadge.bounds, to: self) }
    var titleFrameForTesting: CGRect { titleLabel.convert(titleLabel.bounds, to: self) }
    func simulateSelectForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: info)
    }
    func simulateRenameForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: renameButton)
    }
    func simulateDeleteForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: deleteButton)
    }
}

#endif

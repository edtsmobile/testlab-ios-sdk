#if canImport(UIKit)
import UIKit

/// One crash, opened from the history: its stack trace and the API/app-log window captured around
/// it (FR-038a).
///
/// Full-screen inside the overlay's own window, like `RecordDetailView` and `CaptureLibraryView`,
/// and for the same reason — there is no host view controller to present from (FR-049b, R17).
///
/// ## Where the records come from
///
/// **Only from `crash.logWindow`.** That window is a copy taken at crash time (`CrashReport`), so
/// this screen keeps working after the buffers it came from have been cleared or wrapped — which
/// is the whole point of FR-035c. Reading the live store here would quietly turn a crash report
/// into a view of the current session that happens to have a stack trace at the top.
///
/// ## Layout
///
/// The report blocks are the table's header view rather than a scroll view of their own. A stack
/// trace is long, the record list can be 50 rows per kind, and nesting one scroll inside another
/// is how a list ends up unreachable — the table is the single scroll for the whole screen.
final class CrashReportView: UIView {

    /// The design's `cs-log-tab` pair. "Logs", not the design file's "Logcat" — the same
    /// adaptation the inspector makes, for the same reason (the 2026-08-07 Decision).
    enum Tab: String, CaseIterable {
        case network = "Network"
        case logs = "Logs"
    }

    var onClose: (() -> Void)?
    /// Opens a record from the crash's window in the existing detail screen (FR-027c, FR-037a).
    /// Resolved against `crash.logWindow`, never the live buffers — see the note on this type
    /// (ios-049).
    var onOpenDetail: ((RecordDetailView.Subject, UserAction?) -> Void)?
    /// Fired after a successful manual sync, so the owner can show a toast — this view has no
    /// toast of its own (ios-037, matching Android's `CrashDesktopSyncButton`).
    var onSynced: (() -> Void)?
    /// REPORT BUG in the footer (ios-180, Android `c7249d1`): the controller opens a bug report
    /// prefilled from this crash.
    var onReportBug: ((CrashReport) -> Void)?
    /// SYNC TO INSPECTOR with no desktop: the controller opens the scanner in place.
    var onRequestPairing: (() -> Void)?
    /// Handed the finished Markdown report, so the controller owns the share sheet (ios-055).
    var onShare: ((String) -> Void)?
    /// The crash video's play tap (ios-125). The controller owns the player, as it owns the share
    /// sheet.
    var onPlayRecording: ((URL) -> Void)? {
        get { videoCard.onPlay }
        set { videoCard.onPlay = newValue }
    }
    /// The header's delete. The controller asks first and closes this screen after (ios-115).
    var onDelete: ((CrashReport) -> Void)?

    private let crash: CrashReport
    /// Which crash this screen shows, so a delete from elsewhere can tell whether to close it.
    var crashId: UUID { crash.crashId }
    private var theme: OverlayTheme
    private(set) var tab: Tab = .network

    /// Folded once at open: a crash window cannot change, so re-folding on every reload would be
    /// work for a result that is already known.
    private let requests: [TrafficRequest]
    private let logs: [AppLogEvent]

    private let header = UIView()
    private let backButton = OverlayHeaderChip(kind: .back)
    private let shareButton = UIButton(type: .custom)
    private let deleteButton = UIButton(type: .custom)
    private let title = UILabel()
    private let subtitle = UILabel()
    private let table = UITableView(frame: .zero, style: .plain)
    private let reportHeader = UIView()
    /// The crash's last seconds, first in the report: what happened, before why (ios-125).
    private lazy var videoCard = CrashVideoCard(theme: theme)
    private var sections: [DetailSectionView] = []
    private var syncStatus: CrashSyncStatusView!
    /// Android's sticky footer: REPORT BUG and SYNC TO INSPECTOR side by side (ios-180).
    private let footer = UIView()
    private let reportBugButton = UIButton(type: .custom)
    static let footerButtonHeight: CGFloat = 44
    /// The table's **section** header, not part of `reportHeader` — a plain-style table pins those,
    /// so the tabs stay reachable once the tester has scrolled the stack trace away. Found in a
    /// render: inside the header view they scrolled off with it, and switching tab meant scrolling
    /// all the way back up.
    private let tabBar = CrashTabBar()
    private var tabButtons: [Tab: UIButton] = [:]
    private let emptyFooter = UIView()
    private let emptyState = EmptyStateView(style: .message(""), theme: .devDark)

    /// The last height handed to `tableHeaderView`. Assigning that property forces another layout
    /// pass, so it is only re-assigned when the height actually changed — otherwise the two chase
    /// each other forever.
    private var appliedHeaderHeight: CGFloat = -1

    private(set) var lastCopiedText: String?

    init(crash: CrashReport, theme: OverlayTheme) {
        self.crash = crash
        self.theme = theme
        self.requests = RequestFolder.fold(crash.logWindow.apiLogEvents)
        // Newest first, matching the inspector's default sort — a tester scanning for what
        // happened just before the crash should not have to scroll to the bottom for it.
        self.logs = crash.logWindow.appLogEvents.sorted { $0.loggedAt > $1.loggedAt }
        super.init(frame: .zero)
        build()
        apply(theme: theme)
        updateTabAppearance()
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    // MARK: - Building

    private func build() {
        backButton.addTarget(self, action: #selector(handleBack), for: .touchUpInside)

        // The type, verbatim — `NSInvalidArgumentException` or `SIGSEGV`, whichever it was.
        title.text = crash.exceptionType
        title.font = UIFont.overlay(ofSize: 15, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        subtitle.text = CrashReportView.crashedAtText(crash.crashedAt)
        subtitle.font = .overlay(ofSize: 11)

        // In the header rather than as a section action: a shared crash is the *whole* report —
        // exception, device, the complete trace and the pre-crash window — and every existing
        // per-section copy button is deliberately one section only (FR-027c).
        shareButton.setImage(
            OverlayGlyph.share.image(size: CGSize(width: 14, height: 14)), for: .normal
        )
        shareButton.accessibilityLabel = "Share crash report"
        shareButton.layer.cornerRadius = OverlayTheme.Radius.medium
        shareButton.layer.borderWidth = 1
        shareButton.addTarget(self, action: #selector(handleShare), for: .touchUpInside)

        // Beside Share, as Android's detail header has it (ios-115). Same square as Share so the
        // two read as one group, tinted danger so it is never mistaken for it.
        deleteButton.setImage(
            OverlayGlyph.trash.image(size: CGSize(width: 14, height: 14)), for: .normal
        )
        deleteButton.accessibilityLabel = "Delete crash report"
        deleteButton.layer.cornerRadius = OverlayTheme.Radius.medium
        deleteButton.layer.borderWidth = 1
        deleteButton.addTarget(self, action: #selector(handleDelete), for: .touchUpInside)

        [backButton, title, subtitle, deleteButton, shareButton].forEach(header.addSubview)
        addSubview(header)

        var ordered: [UIButton] = []
        for tab in Tab.allCases {
            let button = UIButton(type: .custom)
            button.titleLabel?.font = .overlay(ofSize: 12, weight: .semibold)
            button.addTarget(self, action: #selector(handleTabTap(_:)), for: .touchUpInside)
            tabButtons[tab] = button
            ordered.append(button)
        }
        tabBar.setButtons(ordered)

        reportHeader.addSubview(videoCard)
        refreshRecording()
        buildSections()
        sections.forEach(reportHeader.addSubview)

        syncStatus = CrashSyncStatusView(theme: theme)
        syncStatus.crashedAt = crash.crashedAt
        syncStatus.onTap = { [weak self] in self?.handleSyncTap() }
        syncStatus.onRequestPairing = { [weak self] in self?.onRequestPairing?() }
        syncStatus.layer.cornerRadius = CrashReportView.footerButtonHeight / 2
        footer.addSubview(syncStatus)
        refreshSyncState()

        reportBugButton.setTitle("REPORT BUG", for: .normal)
        reportBugButton.titleLabel?.font = .overlayMono(ofSize: 12, weight: .bold)
        reportBugButton.setImage(
            OverlayGlyph.bug.image(size: CGSize(width: 16, height: 16))?.withRenderingMode(.alwaysTemplate),
            for: .normal
        )
        reportBugButton.imageEdgeInsets = UIEdgeInsets(top: 0, left: -3, bottom: 0, right: 3)
        reportBugButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 3, bottom: 0, right: -3)
        reportBugButton.layer.cornerRadius = CrashReportView.footerButtonHeight / 2
        reportBugButton.accessibilityLabel = "Report this crash as a bug"
        reportBugButton.addTarget(self, action: #selector(handleReportBug), for: .touchUpInside)
        footer.addSubview(reportBugButton)

        table.separatorStyle = .none
        table.dataSource = self
        table.delegate = self
        table.register(TrafficRowCell.self, forCellReuseIdentifier: TrafficRowCell.reuseId)
        table.register(LogRowCell.self, forCellReuseIdentifier: LogRowCell.reuseId)
        table.tableHeaderView = reportHeader
        if #available(iOS 15.0, *) {
            // iOS 15 added a gap above every section header. Zeroed so the tabs sit against the
            // report exactly as they do below the floor.
            table.sectionHeaderTopPadding = 0
        }
        addSubview(table)

        // The empty message is the table's **footer**, so it appears under the pinned tabs where
        // the rows would have been. As a floating label it sat over the exception card — a message
        // about the list, nowhere near the list.
        emptyFooter.addSubview(emptyState)
        addSubview(footer)
    }

    /// The design's exception block and details block, built from the sections ios-010 already
    /// has — a crash report is a detail page over stored records, not a new kind of screen.
    private func buildSections() {
        let exception = DetailSectionView(
            title: "Exception", monospacedText: crash.message, searchable: false, theme: theme,
            onCopy: { [weak self] in self?.copy($0) }
        )

        let stack = DetailSectionView(
            title: "Stack Trace",
            // An empty trace is said out loud. A blank card reads as a rendering bug, when what
            // it means is that the process died before the frames reached the file.
            monospacedText: crash.stackTrace.isEmpty
                ? "No stack trace was captured."
                : crash.stackTrace,
            searchable: false, theme: theme, onCopy: { [weak self] in self?.copy($0) }
        )

        var rows: [(String, String)] = [
            ("Exception Type", crash.exceptionType),
            ("Crashed At", CrashReportView.crashedAtText(crash.crashedAt)),
            ("App Build", crash.appBuild),
            ("OS Version", crash.osVersion),
            // FR-038b: the SDK must never suppress a host's own handler. Reported rather than
            // assumed, because "Crashlytics also got this" is the first thing a host developer
            // asks when a QA SDK is in the build.
            ("Host Handler", crash.handledByHost ? "Chained" : "None installed")
        ]
        // Which run this was. Absent rather than placeholder-filled when the crash carries no
        // session: everything recorded before ios-026 has none, and a row reading "—" would look
        // like a session that failed to record rather than one that was never written.
        if let sessionId = crash.sessionId {
            // The name if the session is still on the device, the id if it has been evicted — the
            // id is what the desktop matches on, so it is the useful fallback rather than "gone".
            rows.append(("Session", sessionName ?? sessionId.uuidString))
        }
        rows.append((
            "Captured Activity",
            "\(requests.count) net · \(logs.count) logs"
        ))
        let details = DetailSectionView(
            title: "Details", rows: rows, theme: theme,
            onCopy: { [weak self] in self?.copy($0) }
        )
        // The honest limit, shown only where it applies: a signal handler cannot read a ring
        // buffer, so the signal path joins the window from `CrashWindowMirror`, which refreshes at
        // most once a second. The `NSException` path snapshots the live buffers at crash time and
        // has no such gap — showing this caveat there would be a warning about nothing.
        if PendingCrash.isSignalName(crash.exceptionType) {
            details.setFootnote(
                "Captured from the pre-serialised crash window, refreshed at most once a second. "
                    + "The activity below can lag the crash by up to 1 s."
            )
        }

        sections = [exception, stack, details]
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.background.uiColor
        header.backgroundColor = theme.surface.uiColor
        backButton.apply(theme: theme)
        shareButton.tintColor = theme.foreground.uiColor
        shareButton.backgroundColor = theme.surface.uiColor
        shareButton.layer.borderColor = theme.border.uiColor.cgColor
        deleteButton.tintColor = theme.danger.uiColor
        deleteButton.backgroundColor = theme.surface.uiColor
        deleteButton.layer.borderColor = theme.border.uiColor.cgColor
        title.textColor = theme.danger.uiColor
        subtitle.textColor = theme.muted.uiColor
        table.backgroundColor = theme.background.uiColor
        emptyState.apply(theme: theme)
        videoCard.apply(theme: theme)
        // Opaque: a pinned section header floats over the rows, and a transparent one would show
        // them sliding underneath the tab titles.
        tabBar.apply(background: theme.background.uiColor, indicator: theme.accent.uiColor)
        sections.forEach { $0.apply(theme: theme) }
        syncStatus?.apply(theme: theme)
        footer.backgroundColor = theme.background.uiColor
        footer.layer.borderColor = theme.border.uiColor.cgColor
        reportBugButton.backgroundColor = theme.accent.uiColor
        reportBugButton.setTitleColor(theme.textOnAccent.uiColor, for: .normal)
        reportBugButton.tintColor = theme.textOnAccent.uiColor
        updateTabAppearance()
        table.reloadData()
    }

    // MARK: - Tabs

    func select(_ tab: Tab) {
        guard tab != self.tab else { return }
        self.tab = tab
        updateTabAppearance()
        setNeedsLayout()
        reload()
    }

    private func updateTabAppearance() {
        for (candidate, button) in tabButtons {
            // The count is in the tab, as the design has it — and it counts **requests**, not the
            // phase events the window holds, so it agrees with the rows underneath it.
            let count = candidate == .network ? requests.count : logs.count
            button.setTitle("\(candidate.rawValue) (\(count))", for: .normal)
            button.setTitleColor(
                candidate == tab ? theme.accent.uiColor : theme.muted.uiColor, for: .normal
            )
        }
        tabBar.selectedIndex = Tab.allCases.firstIndex(of: tab) ?? 0
    }

    private func reload() {
        let isEmpty = tab == .network ? requests.isEmpty : logs.isEmpty
        // Specific to the crash, not the generic "nothing captured yet" of a live tab: this window
        // is finished, and nothing will arrive in it later.
        // Android's wording (`CrashHistoryTab`'s pre-crash sections), which is also more precise
        // than what was here: this window is finished and nothing will arrive in it later, so
        // "recorded" is the right tense — a live tab's "captured yet" would be a promise the
        // screen cannot keep (ios-051).
        emptyState.apply(style: .message(
            tab == .network
                ? "No pre-crash network activity recorded."
                : "No pre-crash app logs recorded."
        ))
        if isEmpty { sizeEmptyFooter(width: bounds.width) }
        table.tableFooterView = isEmpty ? emptyFooter : nil
        table.reloadData()
        setNeedsLayout()
    }

    // MARK: - Copy

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        lastCopiedText = text
    }

    // MARK: - Desktop sync (ios-037)

    /// Read fresh from `PairingCoordinator`, not cached — the transport state can change while
    /// this screen is open (a reconnect completing, a drop), and the button must reflect that
    /// without the tester having to close and reopen the sheet. The owner calls this from the
    /// same `onStateChange` handler that already updates the connection row (`OverlayController`).
    /// Re-reads where this crash's video stands: called when the launch's recordings finish
    /// compiling, so a report already open shows the video instead of the spinner.
    func refreshRecording() {
        videoCard.show(CrashVideoCard.state(for: crash))
        setNeedsLayout()
    }

    func refreshSyncState() {
        if PairingCoordinator.shared.hasStreamedCrash(crash.crashId) {
            syncStatus.setState(.synced)
            return
        }
        switch PairingCoordinator.shared.state {
        case .paired:
            syncStatus.setState(.ready)
        case .connecting, .handshaking, .reconnecting:
            syncStatus.setState(.connecting)
        case .idle, .refused:
            syncStatus.setState(.offline)
        }
    }

    private func handleSyncTap() {
        guard PairingCoordinator.shared.syncCrash(crash) else { return }
        syncStatus.setState(.synced)
        onSynced?()
    }

    @objc private func handleReportBug() { onReportBug?(crash) }

    /// What REPORT BUG opens with (ios-180): Android's `[Crash] <class>: <message>` title (the
    /// message cut at 60), its `formatCrashAsBugDescription` Markdown, P0, and the crash's own
    /// window as the diagnostics.
    static func bugPrefill(for crash: CrashReport, device: DeviceInfo = .current) -> BugReportView.Prefill {
        var lines = ["### Crash Overview", "- **Exception**: `\(crash.exceptionType)`"]
        if !crash.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("- **Message**: \(crash.message)")
        }
        lines.append("- **Timestamp**: \(CrashSyncStatusView.syncTimeText(crash.crashedAt))")
        lines += ["", "### Device Info", "- **Device**: \(device.model)", "- **OS**: iOS \(crash.osVersion)"]
        lines += ["", "### Stack Trace", "```", crash.stackTrace, "```"]
        return BugReportView.Prefill(
            title: "[Crash] \(crash.exceptionType): \(crash.message.prefix(60))",
            description: lines.joined(separator: "\n"),
            severity: .p0,
            context: crash.logWindow
        )
    }

    @objc private func handleBack() { onClose?() }
    @objc private func handleDelete() { onDelete?(crash) }

    @objc private func handleTabTap(_ sender: UIButton) {
        guard let tapped = tabButtons.first(where: { $0.value === sender })?.key else { return }
        select(tapped)
    }

    /// The run this crash belongs to, named. An unrenamed session's name **is** its start time
    /// (`RecordedSession.defaultName`), which is what makes a session legible to a human without
    /// the id being a timestamp (ios-057).
    ///
    /// Read here rather than in `CrashShareReport` for the reason ios-049 gives: a formatter that
    /// reaches into a store resolves against whatever the store holds *now*, and this screen shows
    /// a crash from a previous run.
    private var sessionName: String? {
        guard let sessionId = crash.sessionId else { return nil }
        return TestlabSDKCore.shared.deviceStore?.sessions.all
            .first { $0.sessionId == sessionId }?.name
    }

    /// The whole report, not the section the tester happens to be looking at.
    @objc private func handleShare() {
        onShare?(CrashShareReport.build(crash: crash, device: .current, session: sessionName))
    }

    static func crashedAtText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM yyyy HH:mm:ss"
        return formatter.string(from: date)
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()

        let side: CGFloat = 16
        let top = safeAreaInsets.top
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top + 56)
        backButton.layout(leadingIn: bounds, x: side, y: top + 14)
        shareButton.frame = CGRect(x: bounds.width - side - 30, y: top + 13, width: 30, height: 30)
        deleteButton.frame = shareButton.frame.offsetBy(dx: -(30 + 8), dy: 0)
        let titleX = backButton.frame.maxX + 6
        let titleWidth = max(0, deleteButton.frame.minX - 8 - titleX)
        title.frame = CGRect(x: titleX, y: top + 10, width: titleWidth, height: 20)
        subtitle.frame = CGRect(x: titleX, y: top + 32, width: titleWidth, height: 14)

        let footerHeight = 12 + CrashReportView.footerButtonHeight + max(12, safeAreaInsets.bottom)
        footer.frame = CGRect(x: 0, y: bounds.height - footerHeight, width: bounds.width, height: footerHeight)
        let buttonWidth = (bounds.width - side * 2 - 8) / 2
        reportBugButton.frame = CGRect(
            x: side, y: 12, width: buttonWidth, height: CrashReportView.footerButtonHeight
        )
        syncStatus.frame = CGRect(
            x: reportBugButton.frame.maxX + 8, y: 12, width: buttonWidth, height: CrashReportView.footerButtonHeight
        )
        table.frame = CGRect(
            x: 0, y: header.frame.maxY, width: bounds.width,
            height: max(0, footer.frame.minY - header.frame.maxY)
        )
        emptyState.frame = CGRect(x: side, y: 24, width: bounds.width - side * 2, height: 48)

        layoutReportHeader(width: bounds.width, side: side)
    }

    static let emptyFooterHeight: CGFloat = 88

    /// **The size, once, before it is assigned; never the origin** (ios-124). The table places its
    /// footer below the header and the rows, and keeps its width matched to its own. This used to
    /// set the whole frame on every layout pass, which put the footer back at y = 0, so "No
    /// pre-crash network activity recorded." was drawn over the top of the report, the exception
    /// text first.
    private func sizeEmptyFooter(width: CGFloat) {
        emptyFooter.frame.size = CGSize(width: width, height: CrashReportView.emptyFooterHeight)
    }

    /// Lays the report blocks out and, **only when its height changed**, hands the container back
    /// to the table so it re-measures. A `tableHeaderView` keeps whatever height it had when it
    /// was assigned, so a section that grew after the first pass would be clipped.
    private func layoutReportHeader(width: CGFloat, side: CGFloat) {
        var y: CGFloat = 8
        videoCard.frame = CGRect(x: side, y: y, width: width - side * 2, height: CrashVideoCard.height)
        y += CrashVideoCard.height + 12
        for section in sections {
            let height = section.height(forWidth: width - side * 2)
            section.frame = CGRect(x: side, y: y, width: width - side * 2, height: height)
            y += height + 12
        }

        let total = y - 4
        reportHeader.frame = CGRect(x: 0, y: 0, width: width, height: total)
        guard abs(total - appliedHeaderHeight) > 0.5 else { return }
        appliedHeaderHeight = total
        table.tableHeaderView = reportHeader
    }

    // MARK: - Test seams
    /// The shared header chip (ios-091), so a test can compare it against the other screens'.
    var headerChipForTesting: OverlayHeaderChip? { backButton }


    func simulateBackForTesting() { handleBack() }
    var videoCardForTesting: CrashVideoCard { videoCard }
    func simulateDeleteForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: deleteButton)
    }
    var deleteButtonFrameForTesting: CGRect { deleteButton.frame }
    var shareButtonFrameForTesting: CGRect { shareButton.frame }
    var titleFrameForTesting: CGRect { title.frame }
    /// ios-101 — so a test can ask whether the list clears the home indicator.
    var tableForTesting: UITableView { table }
    func simulateTabTapForTesting(_ tab: Tab) {
        guard let button = tabButtons[tab] else { return }
        OverlaySheetView.invokeTouchUpInsideForTesting(on: button)
    }
    /// Through the table's real delegate callback, so an unwired list fails the test.
    func simulateRowTapForTesting(_ row: Int) {
        tableView(table, didSelectRowAt: IndexPath(row: row, section: 0))
    }
    var crashForTesting: CrashReport { crash }
    func simulateShareForTesting() { handleShare() }
    var syncStatusForTesting: CrashSyncStatusView { syncStatus }
    var reportBugButtonForTesting: UIButton { reportBugButton }
    var footerFrameForTesting: CGRect { footer.frame }
    func simulateReportBugForTesting() { handleReportBug() }
    func simulateSyncTapForTesting() { syncStatus.simulateTapForTesting() }
    func scrollForTesting(to offset: CGFloat) {
        table.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
        table.layoutIfNeeded()
    }
    /// Where the tab bar actually sits on screen — the assertion for its pinning.
    var tabBarTopForTesting: CGFloat { tabBar.convert(tabBar.bounds, to: self).minY }
    var visibleRowCountForTesting: Int { tab == .network ? requests.count : logs.count }
    var visibleRequestsForTesting: [TrafficRequest] { requests }
    var visibleLogsForTesting: [AppLogEvent] { logs }
    var emptyMessageForTesting: String? { emptyState.isHidden ? nil : emptyState.messageForTesting }
    /// ios-124 — where the empty message actually is, in this view's coordinates.
    var emptyMessageFrameForTesting: CGRect { emptyState.convert(emptyState.bounds, to: self) }
    var tabBarFrameForTesting: CGRect { tabBar.convert(tabBar.bounds, to: self) }
    var tabTitlesForTesting: [String] {
        Tab.allCases.compactMap { tabButtons[$0]?.title(for: .normal) }
    }
    var sectionTitlesForTesting: [String] { sections.compactMap { $0.sectionTitle } }
    var titleFontForTesting: UIFont? { title.font }
    func sectionForTesting(_ title: String) -> DetailSectionView? {
        sections.first { $0.sectionTitle == title }
    }
}

/// The design's `cs-log-tab` row, as a view that lays out its own buttons — it is handed to the
/// table as a section header, so it is sized by the table rather than by its owner.
final class CrashTabBar: UIView {

    static let height: CGFloat = 38

    private(set) var buttons: [UIButton] = []
    private let indicator = UIView()

    var selectedIndex = 0 { didSet { setNeedsLayout() } }

    func setButtons(_ buttons: [UIButton]) {
        self.buttons.forEach { $0.removeFromSuperview() }
        self.buttons = buttons
        buttons.forEach(addSubview)
        addSubview(indicator)
        setNeedsLayout()
    }

    func apply(background: UIColor, indicator colour: UIColor) {
        backgroundColor = background
        indicator.backgroundColor = colour
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !buttons.isEmpty else { return }
        let width = bounds.width / CGFloat(buttons.count)
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(
                x: CGFloat(index) * width, y: 0, width: width, height: bounds.height - 2
            )
        }
        indicator.frame = CGRect(
            x: CGFloat(selectedIndex) * width, y: bounds.height - 2, width: width, height: 2
        )
    }
}

// MARK: - Table

extension CrashReportView: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        tab == .network ? requests.count : logs.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        // The inspector's own cells, configured the same way. A second row renderer for crash
        // windows would drift from the live list, and the tester would be comparing the run that
        // crashed against a screen that behaves differently from the one they know.
        switch tab {
        case .network:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: TrafficRowCell.reuseId, for: indexPath
            ) as! TrafficRowCell
            if requests.indices.contains(indexPath.row) {
                cell.configure(with: requests[indexPath.row], theme: theme)
            }
            return cell

        case .logs:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: LogRowCell.reuseId, for: indexPath
            ) as! LogRowCell
            if logs.indices.contains(indexPath.row) {
                cell.configure(with: logs[indexPath.row], theme: theme)
            }
            return cell
        }
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        tab == .network ? 62 : 72
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        tabBar
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        CrashTabBar.height
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        switch tab {
        case .network:
            guard requests.indices.contains(indexPath.row) else { return }
            let request = requests[indexPath.row]
            onOpenDetail?(.request(request), crash.logWindow.action(for: request.actionId))
        case .logs:
            guard logs.indices.contains(indexPath.row) else { return }
            let log = logs[indexPath.row]
            onOpenDetail?(.log(log), crash.logWindow.action(for: log.actionId))
        }
    }
}

#endif

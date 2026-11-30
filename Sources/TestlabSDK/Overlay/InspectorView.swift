#if canImport(UIKit)
import UIKit

/// The inspector — FR-027b's separate tabs for API traffic and app logs, with a running
/// total/success/error summary, search, sort order, filters, and a per-tab clear that requires
/// explicit confirmation.
///
/// Mounted into `OverlaySheetView.content`, replacing ios-008's `OverlayStatusView`.
///
/// ## Reading the store
///
/// Straight from `TestlabSDKCore.shared.deviceStore.live`, from inside the package. There is
/// deliberately **no public read API** (the 2026-08-03 Decision): reading captured records is the
/// overlay's job, and adding a host-facing accessor to make this convenient would be an
/// unsanctioned change to a contract shared with Android.
final class InspectorView: UIView {

    /// Which tab is showing. Raw values are the tab titles.
    ///
    /// "Logs", not the design file's "Logcat": `logcat` is Android's logging system and means
    /// nothing on iOS. The design is shared by both SDKs and is authoritative for *structure*,
    /// which this follows exactly — see the 2026-08-07 Decision.
    enum Tab: String, CaseIterable {
        case network = "Network"
        case logs = "Logs"
        // No Actions tab (ios-149, removed at the owner's request; ios-066 had added it). Android
        // has these two only, and every action already heads its group under Group by → Action.
    }

    private(set) var tab: Tab = .network
    private(set) var trafficQuery = TrafficQuery()
    private(set) var logQuery = LogQuery()

    private let tabBar = UIView()
    private var tabButtons: [Tab: UIButton] = [:]
    private let tabIndicator = UIView()
    private let toolbar = UIView()
    private let searchField = UITextField()
    /// Group-by, an icon between the search field and the filter (ios-148). It opens
    /// `GroupModeTray`; the chips it replaces had a row of their own.
    private let groupButton = UIButton(type: .custom)
    private let filterButton = UIButton(type: .custom)
    private let clearButton = UIButton(type: .custom)
    /// Shares the list as it is on screen — filtered, searched, sorted (ios-086).
    private let shareButton = UIButton(type: .custom)
    private let summary = SummaryStrip()
    private let table = UITableView(frame: .zero, style: .plain)

    /// How far the list is scrolled from its top, in points (ios-090). The sheet turns this into
    /// its header's collapse; the inspector deliberately does not know that — it reports a scroll,
    /// not a header height, so a second reader (the capture library, say) needs no new seam.
    var onScroll: ((CGFloat) -> Void)?
    private let emptyState = EmptyStateView(style: .message(""), theme: .devDark)
    /// Says the buffer wrapped (ios-042).
    ///
    /// Chrome above the list, not a table footer. A footer is where the eviction *happened* —
    /// under the oldest row — and with the default newest-first order that is 500 rows down,
    /// which is as good as not saying it at all (the ios-038 lesson). This states a fact about
    /// the buffer, not about a position in the list, so it belongs where it is always read.
    private let evictionNotice = UILabel()

    private var theme: OverlayTheme
    private var refreshTimer: Timer?

    /// The rows currently displayed. Recomputed on refresh and on any query change.
    private var requests: [TrafficRequest] = []
    private var logs: [AppLogEvent] = []

    /// Which axis the list is grouped on, or none (FR-039b, extended to a second axis at
    /// ios-041). Switching loses no records — the same filtered set is nested under its
    /// originating action, under the host it went to, or listed flat in time order.
    private(set) var groupMode = InspectorView.storedGroupMode
    private var groups: [ActionGroup] = []

    /// How many records the tab holds *before* the query narrows it, so an export can say it is
    /// showing 12 of 48 rather than implying the 12 are everything.
    private var totals: (requests: Int, logs: Int) = (0, 0)

    /// Grouped on *some* axis, as it is actually rendering. Kept because FR-039e is a two-state
    /// requirement — grouped or flat, losslessly switchable — and it is what the ios-011 and
    /// ios-038 tests assert.
    ///
    /// Reads the **effective** mode, not the stored one: on the Logs tab a stored `baseURL` is
    /// rendered flat, and a data source that disagreed with `reload` about which of those is
    /// happening reports `groups.count == 0` sections over a list that has rows — an empty tab.
    var isGrouped: Bool { effectiveGroupMode != .flat }

    /// Which groups the tester has collapsed (ios-038), by `ActionGroup.collapseKey`.
    ///
    /// Collapsed rather than expanded is the set that is stored, so a group is expanded by
    /// default and one that arrives while the tester is reading — the list refreshes every two
    /// seconds — shows its records rather than hiding them.
    private var collapsedGroupKeys: Set<String> = []

    /// Which axis the list is grouped on.
    ///
    /// `flat` is the default, matching Android's `apiGroupedByAction = false`. ios-038 is what
    /// makes that defensible: before it, the only way in was an unlabelled icon, and defaulting
    /// off meant the feature was invisible. Now all three modes are named on screen.
    enum GroupMode: String, CaseIterable {
        case action, baseURL = "base_url", flat

        /// The chip's text. "Action", not "Grouped": with two axes, "Grouped" would no longer
        /// say *by what*.
        var title: String {
            switch self {
            case .action:  return "Action"
            case .baseURL: return "Base URL"
            case .flat:    return "Flat"
            }
        }

        /// A log line has no URL, so the base-URL axis does not exist on the Logs tab — the chip
        /// is not offered there rather than offered and inert (FR-050b).
        func isAvailable(onLogsTab: Bool) -> Bool { !(onLogsTab && self == .baseURL) }
    }

    /// Remembered across launches, like the theme: a tester who works in grouped mode is
    /// relaunching a build constantly (ios-007 makes crash-and-relaunch routine) and should not
    /// re-pick it every time.
    static let groupModeDefaultsKey = "com.testlabsdk.overlay.groupMode"
    /// ios-011's boolean, read once so a tester who had chosen grouped mode before ios-041 keeps
    /// it. Written by nothing now.
    static let groupingDefaultsKey = "com.testlabsdk.overlay.grouped"

    static var storedGroupMode: GroupMode {
        get {
            let defaults = UserDefaults.standard
            if let raw = defaults.string(forKey: groupModeDefaultsKey),
               let mode = GroupMode(rawValue: raw) {
                return mode
            }
            return defaults.bool(forKey: groupingDefaultsKey) ? .action : .flat
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: groupModeDefaultsKey) }
    }

    /// ios-011's two-state accessor, over the stored mode.
    static var storedGrouping: Bool { storedGroupMode != .flat }

    /// Asks the host controller to present something modal over the sheet.
    var onPresentSortFilter: ((InspectorView) -> Void)?
    /// Asks the controller for the group-by tray (ios-148), as for sort and filter.
    var onPresentGroupMode: ((InspectorView) -> Void)?
    var onPresentClearConfirmation: ((InspectorView) -> Void)?
    /// Handed the exported text, so the controller can present a share sheet from itself (ios-086).
    var onShareList: ((String) -> Void)?
    /// The share button on an empty list (ios-118). The owner shows the toast.
    var onNothingToShare: (() -> Void)?
    /// Opens the full-screen detail for a tapped row (FR-027c, FR-037a).
    /// Carries the resolved `UserAction` alongside the record (ios-049): the presenter has no way
    /// to know which source the record came from, and resolving against the wrong one names the
    /// wrong action.
    var onOpenDetail: ((RecordDetailView.Subject, UserAction?) -> Void)?

    init(theme: OverlayTheme) {
        self.theme = theme
        super.init(frame: .zero)
        build()
        apply(theme: theme)
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    deinit { refreshTimer?.invalidate() }

    // MARK: - Building

    private func build() {
        for tab in Tab.allCases {
            let button = UIButton(type: .custom)
            button.setTitle(tab.rawValue, for: .normal)
            button.titleLabel?.font = .overlay(ofSize: 12, weight: .semibold)
            button.addTarget(self, action: #selector(handleTabTap(_:)), for: .touchUpInside)
            tabButtons[tab] = button
            tabBar.addSubview(button)
        }
        tabBar.addSubview(tabIndicator)
        addSubview(tabBar)

        searchField.font = .overlay(ofSize: 13)
        searchField.borderStyle = .none
        searchField.autocorrectionType = .no
        searchField.autocapitalizationType = .none
        searchField.clearButtonMode = .whileEditing
        searchField.returnKeyType = .search
        searchField.layer.cornerRadius = OverlayTheme.Radius.medium
        searchField.layer.borderWidth = 1
        searchField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        searchField.leftViewMode = .always
        searchField.addTarget(self, action: #selector(handleSearchChanged), for: .editingChanged)
        toolbar.addSubview(searchField)

        groupButton.setImage(OverlayGlyph.group.image(size: CGSize(width: 14, height: 14)), for: .normal)
        groupButton.accessibilityLabel = "Group by"
        groupButton.addTarget(self, action: #selector(handleGroupTap), for: .touchUpInside)

        filterButton.setImage(OverlayGlyph.sliders.image(size: CGSize(width: 14, height: 14)), for: .normal)
        filterButton.accessibilityLabel = "Sort and filter"
        filterButton.addTarget(self, action: #selector(handleFilterTap), for: .touchUpInside)

        clearButton.setImage(OverlayGlyph.trash.image(size: CGSize(width: 14, height: 14)), for: .normal)
        clearButton.accessibilityLabel = "Clear this tab"
        clearButton.addTarget(self, action: #selector(handleClearTap), for: .touchUpInside)

        shareButton.setImage(OverlayGlyph.share.image(size: CGSize(width: 14, height: 14)), for: .normal)
        shareButton.accessibilityLabel = "Share this list"
        shareButton.addTarget(self, action: #selector(handleShareTap), for: .touchUpInside)

        for button in [groupButton, filterButton, clearButton, shareButton] {
            button.layer.cornerRadius = OverlayTheme.Radius.medium
            button.layer.borderWidth = 1
            toolbar.addSubview(button)
        }
        addSubview(toolbar)
        addSubview(summary)

        table.separatorStyle = .none
        table.dataSource = self
        table.delegate = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 56
        table.keyboardDismissMode = .onDrag
        table.register(TrafficRowCell.self, forCellReuseIdentifier: TrafficRowCell.reuseId)
        table.register(LogRowCell.self, forCellReuseIdentifier: LogRowCell.reuseId)
        table.register(
            ActionGroupHeaderView.self,
            forHeaderFooterViewReuseIdentifier: ActionGroupHeaderView.reuseId
        )
        table.sectionHeaderHeight = ActionGroupHeaderView.height
        // No footers. A plain table reserves footer space per section, which over a run with
        // several empty groups (FR-039d makes those normal) turns the screen into mostly gaps.
        // Group separation comes from the header card's own inset.
        table.sectionFooterHeight = 0
        table.estimatedSectionFooterHeight = 0
        // iOS 15 added ~22 pt above every section header by default, on top of the header card's
        // own 12 pt inset. Over a run with several groups that is most of a screen spent on gaps,
        // and it reads as the groups having drifted apart rather than as padding. Same fix, same
        // reason as the crash report's tab bar (the 2026-08-13 Decision).
        if #available(iOS 15.0, *) { table.sectionHeaderTopPadding = 0 }
        addSubview(table)

        addSubview(emptyState)

        evictionNotice.numberOfLines = 0
        evictionNotice.textAlignment = .center
        evictionNotice.font = .overlay(ofSize: 10)
        evictionNotice.layer.cornerRadius = OverlayTheme.Radius.medium
        evictionNotice.layer.borderWidth = 1
        evictionNotice.isHidden = true
        addSubview(evictionNotice)
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.background.uiColor
        tabBar.backgroundColor = theme.surface.uiColor
        toolbar.backgroundColor = theme.background.uiColor
        tabIndicator.backgroundColor = theme.accent.uiColor

        searchField.backgroundColor = theme.surface.uiColor
        searchField.textColor = theme.foreground.uiColor
        searchField.layer.borderColor = theme.border.uiColor.cgColor
        searchField.attributedPlaceholder = NSAttributedString(
            string: searchPlaceholder,
            attributes: [.foregroundColor: theme.muted.uiColor]
        )
        // The keyboard follows the overlay's theme, not the host's — the field lives in our
        // window, and a light keyboard under a dark sheet looks like a rendering bug.
        KeyboardDoneBar.dress(searchField, theme: theme)

        for button in [groupButton, filterButton, clearButton] {
            button.backgroundColor = theme.surface.uiColor
            button.layer.borderColor = theme.border.uiColor.cgColor
            button.tintColor = theme.muted.uiColor
        }
        updateGroupModeRow()
        table.backgroundColor = theme.background.uiColor
        emptyState.apply(theme: theme)
        evictionNotice.textColor = theme.muted.uiColor
        evictionNotice.backgroundColor = theme.surface.uiColor
        evictionNotice.layer.borderColor = theme.border.uiColor.cgColor
        summary.apply(theme: theme)

        updateTabAppearance()
        updateFilterButtonAppearance()
        table.reloadData()
    }

    /// `EphemeralLogStore.hasOverflowed` was written at ios-002 and read by nothing until now —
    /// the third time this project has found a half-wired requirement by grepping for callers
    /// (after `removeFile()` at ios-007 and `reconnectToLastDesktop` at ios-014). Left unsaid, a
    /// wrapped buffer reads as capture having stopped, and ios-042's smaller app-log cap makes
    /// that the normal case rather than a rare one.
    private func updateEvictionNotice() {
        guard let capacity = recordSource?.evictionNotice(for: captureTab) else {
            if !evictionNotice.isHidden {
                evictionNotice.isHidden = true
                setNeedsLayout()
            }
            return
        }
        let wasHidden = evictionNotice.isHidden
        evictionNotice.isHidden = false
        evictionNotice.text = tab == .network
            ? "Older requests dropped: keeping the last \(capacity)."
            : "Older logs dropped: keeping the last \(capacity)."
        // A strip that appears changes where the list starts, so the view that owns that layout
        // has to be invalidated — `isHidden` is not an invalidation (the 2026-08-13 Decision).
        if wasHidden { setNeedsLayout() }
    }

    /// The capture tab behind the inspector tab on screen.
    private var captureTab: QACaptureTab {
        switch tab {
        case .network: return .apiTraffic
        case .logs:    return .appLogs
        }
    }

    private var searchPlaceholder: String {
        switch tab {
        case .network: return "Search requests…"
        case .logs:    return "Search logs…"
        }
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 16

        tabBar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 38)
        let tabWidth = bounds.width / CGFloat(Tab.allCases.count)
        for (index, tab) in Tab.allCases.enumerated() {
            tabButtons[tab]?.frame = CGRect(
                x: CGFloat(index) * tabWidth, y: 0, width: tabWidth, height: 36
            )
        }
        let selectedIndex = CGFloat(Tab.allCases.firstIndex(of: tab) ?? 0)
        tabIndicator.frame = CGRect(
            x: selectedIndex * tabWidth, y: 36, width: tabWidth, height: 2
        )

        toolbar.frame = CGRect(x: 0, y: tabBar.frame.maxY + 8, width: bounds.width, height: 36)
        let buttonSize: CGFloat = 36
        shareButton.frame = CGRect(
            x: bounds.width - side - buttonSize, y: 0, width: buttonSize, height: buttonSize
        )
        clearButton.frame = CGRect(
            x: shareButton.frame.minX - 6 - buttonSize, y: 0, width: buttonSize, height: buttonSize
        )
        filterButton.frame = CGRect(
            x: clearButton.frame.minX - 6 - buttonSize, y: 0, width: buttonSize, height: buttonSize
        )
        // The group icon sits between the search field and the filter (ios-148). Should a tab ever
        // offer no axis, it is gone and the field takes its room.
        groupButton.frame = CGRect(
            x: filterButton.frame.minX - 6 - buttonSize, y: 0, width: buttonSize, height: buttonSize
        )
        let searchEnd = groupButton.isHidden ? filterButton.frame.minX : groupButton.frame.minX
        searchField.frame = CGRect(
            x: side, y: 0, width: max(0, searchEnd - 8 - side), height: buttonSize
        )

        // One row now: the list starts under the toolbar on every tab.
        var listTop = toolbar.frame.maxY + 8
        if tab == .network {
            summary.isHidden = false
            summary.frame = CGRect(x: side, y: listTop, width: bounds.width - side * 2, height: 52)
            listTop = summary.frame.maxY + 8
        } else {
            summary.isHidden = true
        }

        if !evictionNotice.isHidden {
            let width = bounds.width - side * 2
            let height = ceil(
                evictionNotice.sizeThatFits(CGSize(width: width - 16, height: 100)).height
            ) + 12
            evictionNotice.frame = CGRect(x: side, y: listTop, width: width, height: height)
            listTop = evictionNotice.frame.maxY + 8
        }

        table.frame = CGRect(
            x: 0, y: listTop, width: bounds.width, height: max(0, bounds.height - listTop)
        )
        emptyState.frame = table.frame.insetBy(dx: 16, dy: 24)
    }

    // MARK: - Data

    /// Re-reads the store and re-applies the current query.
    ///
    /// Polling rather than observing: `EphemeralLogStore.onChange` fires **inside the store's
    /// lock** (ios-007 wired the crash mirror to it and documented that it must not call back),
    /// so driving UI from it would put a table reload inside a lock every capture path takes.
    func reload() {
        guard let source = recordSource else {
            requests = []
            logs = []
            refreshChrome()
            table.reloadData()
            return
        }

        let folded = RequestFolder.fold(source.apiLogEvents)
        requests = trafficQuery.apply(to: folded)
        logs = logQuery.apply(to: source.appLogEvents)
        // Folded, not raw: the list is one row per request, so "48 requests" has to count what the
        // tester could have seen, never the phase events behind them.
        totals = (folded.count, source.appLogEvents.count)

        // Grouped mode nests the **same filtered set** — FR-039e's "no data loss" is a property
        // of feeding grouping the output of the query rather than a separate path through it.
        switch effectiveGroupMode {
        case .flat:
            groups = []
        case .action:
            groups = ActionGrouper.group(
                actions: source.userActions,
                requests: requests,
                logs: logs,
                sortOrder: tab == .network ? trafficQuery.sortOrder : logQuery.sortOrder,
                hidingEmptyGroups: tab == .network ? trafficQuery.isNarrowing : logQuery.isNarrowing,
                onLogsTab: tab == .logs
            )
        case .baseURL:
            groups = BaseURLGrouper.group(requests: requests)
        }

        refreshChrome()
        table.reloadData()
    }

    /// The summary counts **everything captured**, not the filtered subset — a total that changed
    /// when you searched would stop being a total.
    private func refreshChrome() {
        if let source = recordSource {
            summary.update(with: TrafficSummary(requests: RequestFolder.fold(source.apiLogEvents)))
        }
        updateFilterButtonAppearance()

        // In grouped mode an "empty" screen means no *groups* — a run with actions but no traffic
        // still has something to show, and saying "nothing captured" over visible empty groups
        // would contradict what is on screen.
        let isEmpty: Bool
        if isGrouped {
            isEmpty = groups.isEmpty
        } else {
            switch tab {
            case .network: isEmpty = requests.isEmpty
            case .logs:    isEmpty = logs.isEmpty
            }
        }
        emptyState.isHidden = !isEmpty
        // Share stays live on an empty list and says "Nothing to share yet" when tapped
        // (`handleShareTap`). It used to be dimmed; Android keeps it enabled and explains, and a
        // control that says why it did nothing beats one that silently can't be pressed (ios-118).
        updateEvictionNotice()
        // "Nothing matches" and "nothing captured" are different problems, and telling a tester
        // the wrong one sends them hunting a capture bug that is not there.
        //
        // The two states use **Android's own wording** for the filtered case
        // (`NetworkEmptyState` / `ConsoleEmptyState`), and Android's `TimelineEmptyState` shape
        // for the unfiltered one. What is deliberately *not* copied is Android's structure: its
        // Network tab says "No HTTP transactions matched." whether or not a filter is on, so a
        // tester who has captured nothing at all is told their filters excluded everything. That
        // is the confusion this branch exists to prevent, so iOS keeps the branch and borrows the
        // vocabulary (ios-051).
        let narrowing: Bool
        switch tab {
        case .network: narrowing = trafficQuery.isNarrowing
        case .logs:    narrowing = logQuery.isNarrowing
        }
        // Android's plain-language copy (`b80df5c`, ios-118): its title and subtitle as one line.
        let message: String
        switch (tab, narrowing) {
        case (_, true):
            message = "Nothing matches. Try clearing your search or changing the filters."
        case (.network, false):
            message = "No network activity yet. Requests from the app will show up here as you use it."
        case (.logs, false):
            message = "Nothing in the logs yet. Messages from the app will appear here as you use it."
        }
        emptyState.apply(style: .message(message))
    }

    // MARK: - Read-only replay (FR-027d)

    /// The archived session being replayed, or `nil` for the live buffers.
    private(set) var archive: LogWindow?

    var isReadOnly: Bool { archive != nil }

    /// Where records come from. The live store is read through `TestlabSDKCore` on every call rather
    /// than held, because `resetForTesting` replaces it and a captured reference would go on
    /// serving a store nothing else writes to.
    private var recordSource: InspectorRecordSource? {
        archive ?? TestlabSDKCore.shared.deviceStore?.live
    }

    /// The endpoint and tag chips the sort/filter sheet should offer — derived from **what is on
    /// screen**, live buffers or archive.
    ///
    /// They live here rather than in the controller because this is the type that knows which
    /// source is showing. Built from the live store instead, a replay offered the *live* session's
    /// endpoints: chips that match nothing in the archive, and none for the endpoints it does hold
    /// (ios-025). A filter is a description of the list it filters, or it is a trap.
    var filterableEndpoints: [String] {
        TrafficQuery.endpoints(in: RequestFolder.fold(recordSource?.apiLogEvents ?? []))
    }

    var filterableTags: [String] {
        LogQuery.tags(in: recordSource?.appLogEvents ?? [])
    }

    /// Enters read-only replay of `window`, or returns to the live session with `nil`.
    ///
    /// Filters and the search text are deliberately **kept** across the switch: the tester who
    /// narrowed to failed requests and then opened last night's session meant to look for the same
    /// thing there.
    func replay(_ window: LogWindow?) {
        archive = window
        // Clearing acts on the **live** buffers (FR-035a), which are not what is on screen in a
        // replay. Shown as unavailable rather than hidden or left to do something invisible
        // somewhere else (FR-050b).
        clearButton.isEnabled = window == nil
        clearButton.alpha = window == nil ? 1 : 0.4
        // Polling an archive would re-read a file that cannot change 120 times a minute. The live
        // session goes back to polling; a replay reloads once.
        if window == nil {
            startRefreshing()
        } else {
            stopRefreshing()
            reload()
        }
    }

    func startRefreshing() {
        reload()
        // Ask the host's log store for anything new the moment the tester opens the inspector, so
        // the first look is not empty while the throttle waits.
        refreshHostLogsIfNeeded()
        // Nothing to poll for in a replay — and a timer would fight the archive on every tick.
        guard !isReadOnly else { return }
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(
            withTimeInterval: 0.5, repeats: true
        ) { [weak self] _ in
            self?.reload()
            self?.refreshHostLogsIfNeeded()
        }
    }

    func stopRefreshing() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        searchField.resignFirstResponder()
    }

    var isRefreshing: Bool { refreshTimer != nil }

    // MARK: - Tabs

    /// Pulls the host's `os_log` output, at most every `OSLogHostCapture.minimumInterval`
    /// (ios-021).
    ///
    /// **Driven from the Logs tab rather than a timer** because one `OSLogStore` query costs about
    /// a second whatever it returns — measured — so it is paid only while someone is reading logs,
    /// and never in a replay, where the live store is not what is on screen.
    private func refreshHostLogsIfNeeded() {
        guard tab == .logs, !isReadOnly else { return }
        OSLogHostCapture.shared.refreshIfNeeded()
    }

    func select(_ tab: Tab) {
        guard tab != self.tab else { return }
        self.tab = tab
        refreshHostLogsIfNeeded()
        // Each tab keeps its own search text, so switching to compare traffic against logs does
        // not silently discard what was typed.
        searchField.text = tab == .network ? trafficQuery.searchText : logQuery.searchText
        searchField.attributedPlaceholder = NSAttributedString(
            string: searchPlaceholder,
            attributes: [.foregroundColor: theme.muted.uiColor]
        )
        updateTabAppearance()
        // The Base URL chip is offered on Network only, so the row is rebuilt per tab rather
        // than built once — otherwise the Logs tab would carry an axis it cannot group on.
        updateGroupModeRow()
        setNeedsLayout()
        reload()
    }

    private func updateTabAppearance() {
        for (candidate, button) in tabButtons {
            let isSelected = candidate == tab
            button.setTitleColor(
                isSelected ? theme.accent.uiColor : theme.muted.uiColor, for: .normal
            )
        }
    }

    private func updateFilterButtonAppearance() {
        let narrowing = tab == .network ? trafficQuery.isNarrowing : logQuery.isNarrowing
        filterButton.tintColor = narrowing ? theme.accent.uiColor : theme.muted.uiColor
        filterButton.layer.borderColor = narrowing
            ? theme.accent.uiColor.cgColor
            : theme.border.uiColor.cgColor
    }

    // MARK: - Query mutation

    func update(trafficQuery: TrafficQuery) {
        self.trafficQuery = trafficQuery
        reload()
    }

    func update(logQuery: LogQuery) {
        self.logQuery = logQuery
        reload()
    }

    /// The tab a clear or a filter sheet applies to, as a store tab.
    var activeStoreTab: EphemeralLogStore.Tab { captureTab }

    /// Clears the active tab. Called only after confirmation (FR-027b).
    func clearActiveTab() {
        TestlabSDKCore.shared.deviceStore?.live.clear(activeStoreTab)
        reload()
    }

    // MARK: - Actions

    @objc private func handleTabTap(_ sender: UIButton) {
        guard let tapped = tabButtons.first(where: { $0.value === sender })?.key else { return }
        select(tapped)
    }

    @objc private func handleSearchChanged() {
        let text = searchField.text ?? ""
        switch tab {
        case .network: trafficQuery.searchText = text
        case .logs:    logQuery.searchText = text
        }
        reload()
    }

    /// FR-039e's switchable views. Nothing is discarded — the same query output is either nested
    /// or listed flat, so switching back and forth is lossless by construction.
    func setGrouped(_ grouped: Bool) {
        setGroupMode(grouped ? .action : .flat)
    }

    func setGroupMode(_ mode: GroupMode) {
        guard mode != groupMode else { return }
        groupMode = mode
        InspectorView.storedGroupMode = mode
        updateGroupModeRow()
        reload()
    }

    /// What is actually on screen, which is not always what is stored: the Logs tab has no
    /// base-URL axis, so a tester who left the Network tab in that mode sees a flat log list
    /// rather than a bucket that would be lying about grouping anything.
    var effectiveGroupMode: GroupMode {
        return groupMode.isAvailable(onLogsTab: tab == .logs) ? groupMode : .flat
    }

    /// The axes this tab offers: all three on Network, no Base URL on Logs.
    var availableGroupModes: [GroupMode] {
        GroupMode.allCases.filter { $0.isAvailable(onLogsTab: tab == .logs) }
    }

    /// The group icon (ios-148; it replaced ios-041's chip row at the owner's request). The chips
    /// existed because ios-011's unlabelled icon hid the feature, so the icon now **says** what it
    /// is doing: it turns the accent colour whenever the list is grouped, as the filter does when it
    /// narrows, and VoiceOver reads the current mode. The tray names every mode.
    private func updateGroupModeRow() {
        groupButton.isHidden = availableGroupModes.isEmpty
        let grouped = effectiveGroupMode != .flat
        groupButton.tintColor = (grouped ? theme.accent : theme.muted).uiColor
        groupButton.layer.borderColor = (grouped ? theme.accent : theme.border).uiColor.cgColor
        groupButton.accessibilityValue = effectiveGroupMode.title
        setNeedsLayout()
    }

    @objc private func handleGroupTap() {
        onPresentGroupMode?(self)
    }

    @objc private func handleFilterTap() {
        onPresentSortFilter?(self)
    }

    @objc private func handleClearTap() {
        onPresentClearConfirmation?(self)
    }

    /// Exports the tab that is open, as it is on screen. `onShareList` is `nil` in a context with
    /// nowhere to present a share sheet, which is why this is a callback rather than a direct call.
    /// An empty list says so rather than opening a share sheet with nothing in it (ios-118,
    /// Android's "Nothing to share yet" toast).
    @objc private func handleShareTap() {
        guard !isShownListEmpty else {
            onNothingToShare?()
            return
        }
        onShareList?(exportText())
    }

    /// Whether the rows on screen for this tab are none, after the query.
    var isShownListEmpty: Bool {
        switch tab {
        case .network: return requests.isEmpty
        case .logs:    return logs.isEmpty
        }
    }

    /// Split from the handler so a test can assert the text without a share sheet.
    func exportText() -> String {
        switch tab {
        case .network:
            return ListExportReport.traffic(
                requests, total: totals.requests, narrowed: trafficQuery.isNarrowing
            )
        case .logs:
            return ListExportReport.logs(logs, total: totals.logs, narrowed: logQuery.isNarrowing)
        }
    }

    // MARK: - Test seams

    func simulateTabTapForTesting(_ tab: Tab) {
        guard let button = tabButtons[tab] else { return }
        OverlaySheetView.invokeTouchUpInsideForTesting(on: button)
    }

    func simulateSearchForTesting(_ text: String) {
        searchField.text = text
        searchField.sendActions(for: .editingChanged)
        // `sendActions` is unreliable in a test bundle with no app host (2026-08-07 Decision), so
        // the handler is driven directly as well. Harmless if the action did fire.
        handleSearchChanged()
    }

    /// Chooses a mode as the tray would (ios-148 kept the seam's meaning).
    func simulateGroupModeTapForTesting(_ title: String) {
        guard let mode = availableGroupModes.first(where: { $0.title == title }) else { return }
        setGroupMode(mode)
    }

    var groupModeTitlesForTesting: [String] { availableGroupModes.map(\.title) }
    func simulateGroupButtonTapForTesting() { OverlaySheetView.invokeTouchUpInsideForTesting(on: groupButton) }
    var groupButtonFrameForTesting: CGRect { groupButton.frame }
    var groupButtonTintForTesting: UIColor? { groupButton.tintColor }
    var filterButtonFrameForTesting: CGRect { filterButton.frame }

    /// Taps a group header through the header the table would really show, so the test covers the
    /// dequeue-and-configure path where the toggle closure is wired.
    @discardableResult
    func simulateGroupHeaderTapForTesting(section: Int) -> ActionGroupHeaderView? {
        let header = tableView(table, viewForHeaderInSection: section) as? ActionGroupHeaderView
        header?.simulateToggleTapForTesting()
        return header
    }

    func simulateFilterTapForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: filterButton)
    }

    /// Drives the toolbar's share from a test — the overlay is not scriptable (ios-086).
    func simulateShareTapForTesting() { handleShareTap() }

    func simulateClearTapForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: clearButton)
    }

    /// Drives the table's real delegate callback, so the test exercises the path a tap takes
    /// rather than calling `onOpenDetail` directly.
    func simulateRowTapForTesting(_ row: Int) {
        simulateRowTapForTesting(row: row, section: 0)
    }

    func simulateRowTapForTesting(row: Int, section: Int) {
        self.tableView(table, didSelectRowAt: IndexPath(row: row, section: section))
    }

    var tableForTesting: UITableView { table }
    var groupsForTesting: [ActionGroup] { groups }
    var groupModeForTesting: GroupMode { groupMode }

    var shareButtonIsEnabledForTesting: Bool { shareButton.isEnabled }
    var shareButtonFrameForTesting: CGRect { shareButton.frame }
    var clearButtonFrameForTesting: CGRect { clearButton.frame }
    var searchFieldFrameForTesting: CGRect { searchField.frame }

    var visibleRowCountForTesting: Int {
        switch tab {
        case .network: return requests.count
        case .logs:    return logs.count
        }
    }
    var groupButtonIsHiddenForTesting: Bool { groupButton.isHidden }
    var tabButtonFramesForTesting: [CGRect] { Tab.allCases.compactMap { tabButtons[$0]?.frame } }
    var visibleLogsForTesting: [AppLogEvent] { logs }
    var clearIsEnabledForTesting: Bool { clearButton.isEnabled }
    var emptyMessageForTesting: String? { emptyState.isHidden ? nil : emptyState.messageForTesting }
    var evictionNoticeForTesting: String? { evictionNotice.isHidden ? nil : evictionNotice.text }
    var evictionNoticeFrameForTesting: CGRect { evictionNotice.isHidden ? .zero : evictionNotice.frame }
    var summaryForTesting: TrafficSummary? { summary.lastSummary }
}

// MARK: - Table

extension InspectorView: UITableViewDataSource, UITableViewDelegate {

    /// How far the list has scrolled from its top, for the sheet header to collapse against
    /// (ios-090).
    ///
    /// **Reported raw, including the negative distance of a rubber-band pull past the top.** It
    /// is the truth about the list, and the sheet already clamps the fraction it turns this into
    /// — a second clamp here was added, break-tested, found to change nothing, and removed. Two
    /// mechanisms for one rule means a break to either leaves the suite green, which is how a
    /// guard rots (ios-046, ios-062).
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        onScroll?(scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        isGrouped ? groups.count : 1
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard isGrouped else {
            switch tab {
            case .network: return requests.count
            case .logs:    return logs.count
            }
        }
        guard groups.indices.contains(section) else { return 0 }
        guard isExpanded(groups[section]) else { return 0 }
        return groups[section].recordCount(onLogsTab: tab == .logs)
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard isGrouped, groups.indices.contains(section) else { return nil }
        let group = groups[section]
        let header = tableView.dequeueReusableHeaderFooterView(
            withIdentifier: ActionGroupHeaderView.reuseId
        ) as? ActionGroupHeaderView
        header?.configure(
            with: group, onLogsTab: tab == .logs, theme: theme, isExpanded: isExpanded(group)
        ) { [weak self] in
            self?.toggleGroup(key: group.collapseKey)
        }
        return header
    }

    func isExpanded(_ group: ActionGroup) -> Bool {
        !collapsedGroupKeys.contains(group.collapseKey)
    }

    /// Reloads the whole table rather than the one section: a section reload animates against
    /// index paths that the next refresh tick may already have re-sorted.
    private func toggleGroup(key: String) {
        if collapsedGroupKeys.contains(key) {
            collapsedGroupKeys.remove(key)
        } else {
            collapsedGroupKeys.insert(key)
        }
        table.reloadData()
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        isGrouped ? ActionGroupHeaderView.height : 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch tab {
        case .network:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: TrafficRowCell.reuseId, for: indexPath
            ) as! TrafficRowCell
            if let request = self.request(at: indexPath) {
                cell.configure(
                    with: request, theme: theme,
                    showingHost: effectiveGroupMode != .baseURL
                )
            }
            return cell

        case .logs:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: LogRowCell.reuseId, for: indexPath
            ) as! LogRowCell
            if let log = self.log(at: indexPath) {
                cell.configure(with: log, theme: theme)
            }
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        switch tab {
        case .network:
            guard let request = request(at: indexPath) else { return }
            onOpenDetail?(.request(request), recordSource?.action(for: request.actionId))
        case .logs:
            guard let log = log(at: indexPath) else { return }
            onOpenDetail?(.log(log), recordSource?.action(for: log.actionId))
        }
    }

    /// One index path → one record, in either mode. Both lists read through here so grouped and
    /// flat cannot drift into disagreeing about what row 3 is.
    func request(at indexPath: IndexPath) -> TrafficRequest? {
        guard isGrouped else { return requests.indices.contains(indexPath.row) ? requests[indexPath.row] : nil }
        guard groups.indices.contains(indexPath.section) else { return nil }
        let inGroup = groups[indexPath.section].requests
        return inGroup.indices.contains(indexPath.row) ? inGroup[indexPath.row] : nil
    }

    func log(at indexPath: IndexPath) -> AppLogEvent? {
        guard isGrouped else { return logs.indices.contains(indexPath.row) ? logs[indexPath.row] : nil }
        guard groups.indices.contains(indexPath.section) else { return nil }
        let inGroup = groups[indexPath.section].logs
        return inGroup.indices.contains(indexPath.row) ? inGroup[indexPath.row] : nil
    }
}

/// The design's `summary-strip`: total / success / errors (FR-027b).
final class SummaryStrip: UIView {

    private let totalChip = SummaryChip(label: "TOTAL")
    private let successChip = SummaryChip(label: "SUCCESS")
    private let errorChip = SummaryChip(label: "ERRORS")
    private(set) var lastSummary: TrafficSummary?

    init() {
        super.init(frame: .zero)
        [totalChip, successChip, errorChip].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        totalChip.apply(theme: theme, value: theme.foreground)
        // `.summary-chip.success { color: var(--accent) }` — the design's "success" chip is
        // coloured with the accent token, not the semantic success token (ios-dp-004).
        successChip.apply(theme: theme, value: theme.accent)
        errorChip.apply(theme: theme, value: theme.danger)
    }

    func update(with summary: TrafficSummary) {
        lastSummary = summary
        totalChip.setValue("\(summary.total)")
        successChip.setValue("\(summary.success)")
        errorChip.setValue("\(summary.errors)")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap: CGFloat = 8
        let width = (bounds.width - gap * 2) / 3
        for (index, chip) in [totalChip, successChip, errorChip].enumerated() {
            chip.frame = CGRect(
                x: CGFloat(index) * (width + gap), y: 0, width: width, height: bounds.height
            )
        }
    }
}

private final class SummaryChip: UIView {

    private let value = UILabel()
    private let caption = UILabel()

    init(label: String) {
        super.init(frame: .zero)
        value.font = UIFont.overlayMono(ofSize: 18, weight: .bold)
        value.textAlignment = .center
        value.text = "0"
        caption.text = label
        caption.font = .overlay(ofSize: 9, weight: .semibold)
        caption.textAlignment = .center
        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1
        addSubview(value)
        addSubview(caption)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme, value valueColor: OverlayColor) {
        backgroundColor = theme.surface.uiColor
        layer.borderColor = theme.border.uiColor.cgColor
        value.textColor = valueColor.uiColor
        caption.textColor = theme.muted.uiColor
    }

    func setValue(_ text: String) { value.text = text }

    override func layoutSubviews() {
        super.layoutSubviews()
        value.frame = CGRect(x: 0, y: 8, width: bounds.width, height: 22)
        caption.frame = CGRect(x: 0, y: 32, width: bounds.width, height: 11)
    }
}

#endif

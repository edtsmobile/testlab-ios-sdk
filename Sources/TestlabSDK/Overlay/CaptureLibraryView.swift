#if canImport(UIKit)
import UIKit

/// The on-device capture library (FR-043): review, share and delete captures taken with no
/// session running, and later attach them to a bug.
///
/// Full-screen inside the overlay's own window, like `RecordDetailView`. Attaching to a bug needs
/// a paired desktop and is **not** here — ios-017 owns that, and an inert "Attach" button would
/// breach FR-050b.
final class CaptureLibraryView: UIView {

    var onClose: (() -> Void)?
    var onShare: ((URL) -> Void)?
    /// Handed the captures to file a bug about, so the controller owns presentation (ios-080).
    /// **Plural since ios-093:** a row action sends one, the selection header sends one or two.
    var onReport: (([ScreenCapture]) -> Void)?
    /// Pick mode's answer (ios-106): the captures the report should now carry from the library.
    var onPick: (([ScreenCapture]) -> Void)?
    /// A recording's tap (ios-126). The controller owns the player, as for the crash video.
    var onPlay: ((URL) -> Void)?

    /// **Pick mode (ios-106, Android's `CaptureLibraryPickerSheet`).** The same screen, opened
    /// from a bug report to choose its evidence, rather than a second grid that would drift from
    /// this one. It opens already selecting, with what the report holds pre-checked, and swaps
    /// delete/report for **Attach**. Unchecking is how a capture comes off the report.
    struct Picking {
        let preselected: Set<UUID>
        /// What the report can hold from the library, i.e. its cap less its imports.
        let capacity: Int
    }
    private let picking: Picking?
    private let attachButton = UIButton(type: .custom)

    private let header = UIView()
    private let backButton = OverlayHeaderChip(kind: .back)
    private let title = UILabel()
    private let subtitle = UILabel()
    /// ios-120: how full the library is, and a warning before eviction. Not in pick mode, where
    /// Android's picker sheet has none either.
    private lazy var storageMeter = StorageMeterView(theme: theme)
    private let table = UITableView(frame: .zero, style: .plain)
    /// Illustrated, not a line of text: this screen is empty exactly once — before the tester
    /// has ever taken a capture — and that is when the "how" is worth the space (ios-051).
    private let emptyState = EmptyStateView(
        style: .illustrated(
            // The library's own photo glyph, as the header button and Android's empty state
            // (`Icons.Default.Image`) use (ios-152).
            glyph: .photo,
            // Android's plain-language copy (`b80df5c`, ios-118), less "and recordings": iOS takes
            // none until EX-001 concludes, and promising them would be an inert affordance in
            // words (FR-050b).
            title: "Nothing here yet",
            detail: "Screenshots you take will show up here."
        ),
        theme: .devDark
    )
    private let preview = CapturePreviewView()
    /// Up while the tester is being asked whether they meant it (ios-097).
    private var deleteConfirmation: ConfirmationPopupView?

    /// Management mode (ios-084): long-press a row to enter it with that row selected, tap to
    /// toggle, delete the selection in one go. Entered from the list rather than from a button,
    /// the way Android does it, because a permanent "Select" control is chrome on a screen that is
    /// usually read rather than edited.
    ///
    /// **A contextual header that swaps in over the normal one (ios-093)**, replacing ios-084's
    /// inline row *and* bottom delete bar — the shape Android moved to one day after iOS ported
    /// the old one. It occupies the same frame as `header`, so entering the mode costs the list
    /// no height and nothing reflows: the screen changes what its header *is*, not how much room
    /// it takes.
    private let selectionHeader = UIView()
    private let selectionCloseChip = OverlayHeaderChip(kind: .close)
    private let selectionCount = UILabel()
    /// **One control, not Android's two buttons and not ios-084's either.** All-or-nothing is a
    /// single piece of state, so it is a single toggle whose label says what a tap will *do*.
    /// Android draws it as one icon; `OverlayGlyph` has no select-all mark, and inventing one to
    /// mean "all" is a worse trade than two short words a tester can read (the ios-011 rule).
    private let selectAllToggle = UIButton(type: .custom)
    private let reportSelectedButton = UIButton(type: .custom)
    private let deleteSelectedButton = UIButton(type: .custom)

    /// How many captures a bug report can carry — **read from the screen that owns the number**
    /// rather than copied (ios-096). ios-093 declared a second constant here; two constants for
    /// one rule is exactly the drift ios-054 and ios-099 were about, and this one would have
    /// shown up as a report the library offered and the form then truncated.
    ///
    /// The report action is offered for 1…`maxAttachments` selected and disabled outside that —
    /// an action that silently dropped the sixth selection would be worse than one that says it
    /// cannot.
    static var maxAttachments: Int { BugReportView.maxAttachments }

    private var theme: OverlayTheme
    private var captures: [ScreenCapture] = []
    private(set) var isManaging = false
    private var selected: Set<UUID> = []

    init(theme: OverlayTheme, picking: Picking? = nil) {
        self.theme = theme
        self.picking = picking
        super.init(frame: .zero)
        build()
        apply(theme: theme)
        if let picking = picking {
            isManaging = true
            selected = picking.preselected
        }
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private func build() {
        backButton.addTarget(self, action: #selector(handleBack), for: .touchUpInside)

        title.text = "Captures"
        title.font = .overlay(ofSize: 16, weight: .bold)
        subtitle.font = .overlay(ofSize: 11)

        [backButton, title, subtitle].forEach(header.addSubview)
        addSubview(header)

        table.separatorStyle = .none
        table.dataSource = self
        table.delegate = self
        table.rowHeight = CaptureRowCell.height
        table.register(CaptureRowCell.self, forCellReuseIdentifier: CaptureRowCell.reuseId)
        addSubview(table)

        addSubview(emptyState)
        storageMeter.isHidden = picking != nil
        addSubview(storageMeter)

        selectionCount.font = .overlay(ofSize: 14, weight: .bold)
        // Its own label, not the chip's default "Close": this one leaves *selection*, and a
        // screen reader saying "Close" here would name the wrong thing to leave.
        selectionCloseChip.accessibilityLabel = "Close selection"
        selectionCloseChip.addTarget(
            self, action: #selector(handleExitManagement), for: .touchUpInside
        )
        selectAllToggle.titleLabel?.font = .overlay(ofSize: 12, weight: .semibold)
        selectAllToggle.addTarget(
            self, action: #selector(handleSelectAllToggle), for: .touchUpInside
        )
        reportSelectedButton.setImage(
            OverlayGlyph.bug.image(size: CGSize(width: 18, height: 18)), for: .normal
        )
        reportSelectedButton.accessibilityLabel = "Report selected as bug"
        reportSelectedButton.addTarget(
            self, action: #selector(handleReportSelection), for: .touchUpInside
        )
        deleteSelectedButton.setImage(
            OverlayGlyph.trash.image(size: CGSize(width: 18, height: 18)), for: .normal
        )
        deleteSelectedButton.accessibilityLabel = "Delete selected"
        deleteSelectedButton.addTarget(
            self, action: #selector(handleDeleteSelection), for: .touchUpInside
        )
        for view in [
            selectionCloseChip, selectionCount, selectAllToggle,
            reportSelectedButton, deleteSelectedButton
        ] as [UIView] {
            selectionHeader.addSubview(view)
        }
        attachButton.setTitle("Attach", for: .normal)
        attachButton.titleLabel?.font = .overlay(ofSize: 13, weight: .bold)
        attachButton.isHidden = picking == nil
        attachButton.addTarget(self, action: #selector(handleAttach), for: .touchUpInside)
        selectionHeader.addSubview(attachButton)
        if picking != nil {
            [selectAllToggle, reportSelectedButton, deleteSelectedButton].forEach { $0.isHidden = true }
        }
        selectionHeader.isHidden = true
        addSubview(selectionHeader)

        // On the table, not on each cell: a recognizer per reused cell is one more thing to keep
        // in step with `configure`, and the table already knows which row a point is in.
        let longPress = UILongPressGestureRecognizer(
            target: self, action: #selector(handleLongPress(_:))
        )
        table.addGestureRecognizer(longPress)

        preview.isHidden = true
        preview.onClose = { [weak self] in self?.preview.isHidden = true }
        addSubview(preview)
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.background.uiColor
        header.backgroundColor = theme.surface.uiColor
        backButton.apply(theme: theme)
        title.textColor = theme.foreground.uiColor
        subtitle.textColor = theme.muted.uiColor
        storageMeter.apply(theme: theme)
        table.backgroundColor = theme.background.uiColor
        emptyState.apply(theme: theme)
        preview.apply(theme: theme)
        // The same surface the normal header uses — the bar it replaces, not a new kind of chrome.
        selectionHeader.backgroundColor = header.backgroundColor
        selectionCloseChip.apply(theme: theme)
        selectionCount.textColor = theme.foreground.uiColor
        selectAllToggle.setTitleColor(theme.accent.uiColor, for: .normal)
        attachButton.setTitleColor(theme.accent.uiColor, for: .normal)
        selectAllToggle.setTitleColor(theme.muted.uiColor, for: .disabled)
        reportSelectedButton.tintColor = theme.accent.uiColor
        // Danger, not accent: deleting a selection is the one irreversible thing on this screen.
        deleteSelectedButton.tintColor = theme.danger.uiColor
        table.reloadData()
    }

    /// Scroll to a capture when the library opens (ios-064). The capture just taken is newest and
    /// therefore already at the top, so this is usually a no-op — it exists so the *general* case
    /// is right rather than relying on the sort order to keep being what it is today.
    private var captureToReveal: UUID?

    func reveal(captureId: UUID) {
        captureToReveal = captureId
        revealIfNeeded()
    }

    private func revealIfNeeded() {
        guard let target = captureToReveal,
              let row = captures.firstIndex(where: { $0.captureId == target })
        else { return }
        captureToReveal = nil
        table.scrollToRow(at: IndexPath(row: row, section: 0), at: .top, animated: false)
    }

    func reload() {
        // Newest first: the capture a tester wants is nearly always the one they just took.
        // `TestlabSDK.captures`, not the store: the library is what the SDK captured, and a filed
        // import belongs to its report (ios-104). One filter, in one place.
        captures = TestlabSDK.captures.reversed()
        // A selection can outlive what it pointed at — eviction runs on its own schedule (FR-047).
        // Pruning here keeps "3 selected" from counting captures that are no longer on screen.
        let present = Set(captures.map(\.captureId))
        selected.formIntersection(present)
        // Not in pick mode: an empty library is the empty state, not a reason to close the picker.
        if isManaging && captures.isEmpty && picking == nil { exitManagementMode() }
        emptyState.isHidden = !captures.isEmpty

        let total = captures.reduce(0) { $0 + $1.byteSize }
        let limit = TestlabSDKCore.shared.deviceStore?.captures.limitBytes
            ?? TestlabSDKConfig.defaultCaptureLibraryLimitBytes
        // Every record, not only the ones listed: filed imports and auto evidence count against
        // the cap too, and the cap is what eviction measures.
        storageMeter.update(used: TestlabSDKCore.shared.deviceStore?.captures.totalBytes ?? total, limit: limit)
        subtitle.text = captures.isEmpty
            ? "Nothing stored"
            : "\(captures.count) · \(Self.bytes(total)) of \(Self.bytes(limit))"

        refreshManagementChrome()
        table.reloadData()
        revealIfNeeded()
        setNeedsLayout()
    }

    // MARK: - Management mode (ios-084)

    private func enterManagementMode(selecting capture: ScreenCapture) {
        isManaging = true
        selected = [capture.captureId]
        refreshManagementChrome()
        table.reloadData()
        setNeedsLayout()
    }

    private func exitManagementMode() {
        // Leaving selection *is* leaving the picker; there is no browsing mode behind it.
        if picking != nil {
            onClose?()
            return
        }
        isManaging = false
        selected = []
        refreshManagementChrome()
        table.reloadData()
        setNeedsLayout()
    }

    private func toggle(_ capture: ScreenCapture) {
        if selected.contains(capture.captureId) {
            selected.remove(capture.captureId)
        } else {
            // The capacity guard: past what the report can hold, a tap does nothing, and the
            // "5 of 5" count says why.
            if let picking = picking, selected.count >= picking.capacity { return }
            selected.insert(capture.captureId)
        }
        refreshManagementChrome()
        table.reloadData()
    }

    /// The count, the two header actions and the delete bar all read from `selected`, so there is
    /// one source for "how many are chosen" rather than three that can disagree.
    private func refreshManagementChrome() {
        // The two headers swap; neither ever shows beside the other, and the frame is the same
        // either way, so the list below does not move (ios-093).
        selectionHeader.isHidden = !isManaging
        header.isHidden = isManaging
        selectionCount.text = picking.map { "\(selected.count) of \($0.capacity)" }
            ?? "\(selected.count) selected"

        // One toggle, labelled with what a tap *does* — "All" while something is unselected,
        // "None" once everything is.
        let allSelected = !captures.isEmpty && selected.count >= captures.count
        selectAllToggle.setTitle(allSelected ? "None" : "All", for: .normal)
        selectAllToggle.isEnabled = !captures.isEmpty
        selectAllToggle.accessibilityLabel = allSelected ? "Unselect all" : "Select all"

        // Offered for 1…`maxAttachments`. Disabled rather than hidden: a control
        // that vanishes as the third row is selected reads as a bug, while one that dims says
        // there is a limit — and the count beside it says what the limit is being measured
        // against (FR-050b's reasoning).
        let canReport = (1...Self.maxAttachments).contains(selected.count)
        reportSelectedButton.isEnabled = canReport
        reportSelectedButton.alpha = canReport ? 1 : 0.4

        // Deleting nothing is not an action.
        deleteSelectedButton.isEnabled = !selected.isEmpty
        deleteSelectedButton.alpha = selected.isEmpty ? 0.4 : 1
    }

    @objc private func handleExitManagement() { exitManagementMode() }

    @objc private func handleSelectAllToggle() {
        let allSelected = !captures.isEmpty && selected.count >= captures.count
        selected = allSelected ? [] : Set(captures.map(\.captureId))
        refreshManagementChrome()
        table.reloadData()
    }

    /// Files one bug carrying the selected captures — the entry point ios-080 opened, with the
    /// concrete cap ios-076's media row already enforces.
    @objc private func handleReportSelection() {
        let chosen = captures.filter { selected.contains($0.captureId) }
        guard (1...Self.maxAttachments).contains(chosen.count) else { return }
        onReport?(chosen)
    }

    /// In the library's own order, newest first, which is the order the report lists them.
    @objc private func handleAttach() {
        onPick?(captures.filter { selected.contains($0.captureId) })
    }

    @objc private func handleDeleteSelection() {
        guard !selected.isEmpty else { return }
        let count = selected.count
        confirmDeletion(of: count) { [weak self] in
            guard let self = self else { return }
            TestlabSDKCore.shared.deviceStore?.captures.delete(captureIds: Array(self.selected))
            self.exitManagementMode()
            self.reload()
        }
    }

    /// **Asks before destroying durable data (ios-097).**
    ///
    /// The inspector has asked since FR-027b before clearing a **log buffer** — live working data
    /// a tester expects to roll — while this screen deleted captures, which are durable and which
    /// the tester deliberately kept (FR-035c), without a word. That is backwards, and it is
    /// ios-058's argument about session archives applied one screen over.
    ///
    /// Presented as this screen's own subview rather than through the controller: the library is
    /// already a full-screen view that owns a full-screen child (`preview`), so the popup lands
    /// above its content without a new callback to keep in step.
    private func confirmDeletion(of count: Int, then destroy: @escaping () -> Void) {
        deleteConfirmation?.removeFromSuperview()
        let popup = ConfirmationPopupView(
            title: count == 1 ? "Delete this capture?" : "Delete \(count) captures?",
            // Names what goes and what it costs. No count of bytes: a tester deciding this cares
            // that the image is gone, not that it was 1.2 MB.
            body: count == 1
                ? "The image is removed from this device. This cannot be undone."
                : "\(count) images are removed from this device. This cannot be undone.",
            confirmTitle: "Delete",
            theme: theme
        )
        popup.onCancel = { [weak self] in self?.dismissDeleteConfirmation() }
        popup.onConfirm = { [weak self] in
            self?.dismissDeleteConfirmation()
            destroy()
        }
        popup.frame = bounds
        addSubview(popup)
        deleteConfirmation = popup
    }

    private func dismissDeleteConfirmation() {
        deleteConfirmation?.removeFromSuperview()
        deleteConfirmation = nil
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, !isManaging else { return }
        let point = gesture.location(in: table)
        guard let indexPath = table.indexPathForRow(at: point),
              captures.indices.contains(indexPath.row)
        else { return }
        enterManagementMode(selecting: captures[indexPath.row])
    }

    static func bytes(_ count: Int) -> String {
        if count < 1024 { return "\(count) B" }
        if count < 1024 * 1024 { return String(format: "%.0f KB", Double(count) / 1024) }
        return String(format: "%.1f MB", Double(count) / (1024 * 1024))
    }

    /// Back leaves management mode before it leaves the screen — the same precedence Android's
    /// `BackHandler` gives it, and the one a tester expects from every multi-select list they have
    /// ever used.
    @objc private func handleBack() {
        if isManaging {
            exitManagementMode()
            return
        }
        onClose?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let top = safeAreaInsets.top
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top + 56)
        backButton.layout(leadingIn: bounds, x: 8, y: top + 12)
        title.frame = CGRect(x: backButton.frame.maxX + 6, y: top + 10, width: 220, height: 20)
        subtitle.frame = CGRect(x: backButton.frame.maxX + 6, y: top + 32, width: 260, height: 14)

        // Exactly the normal header's frame — the swap must not move the list (ios-093).
        selectionHeader.frame = header.frame
        selectionCloseChip.layout(leadingIn: bounds, x: 8, y: top + 12)

        // Laid out from the trailing edge inwards, so the count — the only flexible thing here —
        // takes whatever is left. At the 320 pt floor that is still ~140 pt, and the actions
        // never overlap it the way ios-080's sixth header button nearly did.
        let actionSize: CGFloat = 32
        let actionGap: CGFloat = 4
        let actionY = top + 12
        deleteSelectedButton.frame = CGRect(
            x: bounds.width - 8 - actionSize, y: actionY, width: actionSize, height: actionSize
        )
        attachButton.frame = CGRect(x: bounds.width - 8 - 72, y: actionY, width: 72, height: actionSize)
        reportSelectedButton.frame = CGRect(
            x: deleteSelectedButton.frame.minX - actionGap - actionSize, y: actionY,
            width: actionSize, height: actionSize
        )
        let toggleWidth: CGFloat = 44
        selectAllToggle.frame = CGRect(
            x: reportSelectedButton.frame.minX - actionGap - toggleWidth, y: actionY,
            width: toggleWidth, height: actionSize
        )
        let countX = selectionCloseChip.frame.maxX + 8
        let countEnd = picking == nil ? selectAllToggle.frame.minX : attachButton.frame.minX
        selectionCount.frame = CGRect(
            x: countX, y: actionY, width: max(0, countEnd - 6 - countX), height: actionSize
        )

        var tableTop = header.frame.maxY
        if !storageMeter.isHidden {
            let meterHeight = storageMeter.height(forWidth: bounds.width)
            storageMeter.frame = CGRect(x: 0, y: tableTop, width: bounds.width, height: meterHeight)
            tableTop = storageMeter.frame.maxY
        }
        table.frame = CGRect(
            x: 0, y: tableTop, width: bounds.width, height: max(0, bounds.height - tableTop)
        )
        emptyState.frame = table.frame.insetBy(dx: 16, dy: 24)
        preview.frame = bounds
    }

    // MARK: - Actions

    private func share(_ capture: ScreenCapture) {
        // FR-048: a capture leaves the device **only** on an explicit action. This is one.
        onShare?(URL(fileURLWithPath: capture.localPath))
    }

    /// The row's own delete action — gated the same way as the batch one (ios-097). A single
    /// capture is not a smaller decision than three; it is the same decision with a smaller count,
    /// and Android gates both paths too (`9482061`).
    private func delete(_ capture: ScreenCapture) {
        confirmDeletion(of: 1) { [weak self] in
            TestlabSDKCore.shared.deviceStore?.captures.delete(captureId: capture.captureId)
            self?.reload()
        }
    }

    // MARK: - Test seams
    /// The shared header chip (ios-091), so a test can compare it against the other screens'.
    var headerChipForTesting: OverlayHeaderChip? { backButton }


    var captureCountForTesting: Int { captures.count }
    var capturesForTesting: [ScreenCapture] { captures }
    var subtitleForTesting: String? { subtitle.text }
    var storageMeterForTesting: StorageMeterView? { storageMeter.isHidden ? nil : storageMeter }
    var isPreviewVisibleForTesting: Bool { !preview.isHidden }
    var previewForTesting: CapturePreviewView { preview }
    var pendingRevealForTesting: UUID? { captureToReveal }
    func simulateRowTapForTesting(_ row: Int) {
        tableView(table, didSelectRowAt: IndexPath(row: row, section: 0))
    }
    func simulateShareForTesting(_ row: Int) { share(captures[row]) }
    func simulateReportForTesting(_ row: Int) { onReport?([captures[row]]) }
    func simulateDeleteForTesting(_ row: Int) { delete(captures[row]) }

    // Management mode (ios-084) — the overlay is not scriptable, so its gestures are named here.
    func simulateLongPressForTesting(_ row: Int) { enterManagementMode(selecting: captures[row]) }
    /// One toggle since ios-093, so one seam — it does whatever its label says next.
    func simulateSelectAllToggleForTesting() { handleSelectAllToggle() }
    func simulateDeleteSelectionForTesting() { handleDeleteSelection() }
    func simulateReportSelectionForTesting() { handleReportSelection() }
    func simulateExitManagementForTesting() { handleExitManagement() }
    func simulateBackForTesting() { handleBack() }
    var emptyGlyphImageForTesting: UIImage? { emptyState.isHidden ? nil : emptyState.glyphImageForTesting }
    var selectedCountForTesting: Int { selected.count }
    func simulateAttachForTesting() { handleAttach() }
    var isAttachVisibleForTesting: Bool { !attachButton.isHidden }
    /// ios-093 — the contextual header, and the normal one it swaps with.
    var isSelectionHeaderVisibleForTesting: Bool { !selectionHeader.isHidden }
    /// ios-097 — the delete confirmation, and the two buttons a tester can reach on it.
    var deleteConfirmationForTesting: ConfirmationPopupView? { deleteConfirmation }
    func confirmDeleteForTesting() { deleteConfirmation?.simulateConfirmForTesting() }
    func cancelDeleteForTesting() { deleteConfirmation?.simulateCancelForTesting() }
    var isNormalHeaderVisibleForTesting: Bool { !header.isHidden }
    var selectionHeaderFrameForTesting: CGRect { selectionHeader.frame }
    var normalHeaderFrameForTesting: CGRect { header.frame }
    var tableFrameForTesting: CGRect { table.frame }
    var selectionCountTextForTesting: String? { selectionCount.text }
    var selectAllToggleTitleForTesting: String? { selectAllToggle.title(for: .normal) }
    var isSelectAllToggleEnabledForTesting: Bool { selectAllToggle.isEnabled }
    var isReportSelectionEnabledForTesting: Bool { reportSelectedButton.isEnabled }
    var isDeleteSelectionEnabledForTesting: Bool { deleteSelectedButton.isEnabled }
    var selectionCloseChipForTesting: OverlayHeaderChip { selectionCloseChip }
    var selectionActionFramesForTesting: [CGRect] {
        [selectAllToggle.frame, reportSelectedButton.frame, deleteSelectedButton.frame]
    }
    var selectionCountFrameForTesting: CGRect { selectionCount.frame }
    func cellForTesting(_ row: Int) -> CaptureRowCell? {
        table.cellForRow(at: IndexPath(row: row, section: 0)) as? CaptureRowCell
    }
}

extension CaptureLibraryView: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        captures.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: CaptureRowCell.reuseId, for: indexPath
        ) as! CaptureRowCell
        let capture = captures[indexPath.row]
        cell.configure(
            with: capture, theme: theme,
            managing: isManaging, isSelected: selected.contains(capture.captureId)
        )
        cell.onShare = { [weak self] in self?.share(capture) }
        cell.onDelete = { [weak self] in self?.delete(capture) }
        cell.onReport = { [weak self] in self?.onReport?([capture]) }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard captures.indices.contains(indexPath.row) else { return }
        let capture = captures[indexPath.row]
        // In management mode a tap means "choose this", not "open this" — otherwise selecting a
        // second row would put a full-screen preview over the selection the tester is building.
        if isManaging {
            toggle(capture)
            return
        }
        // A recording plays (ios-126); the image preview cannot show a movie.
        if capture.type == .recording {
            onPlay?(URL(fileURLWithPath: capture.localPath))
            return
        }
        preview.show(capture: capture, theme: theme)
    }
}

/// One capture: a thumbnail, its metadata, and share/delete.
final class CaptureRowCell: UITableViewCell {

    static let reuseId = "CaptureRowCell"
    static let height: CGFloat = 88

    var onShare: (() -> Void)?
    var onDelete: (() -> Void)?
    /// Files a bug with this capture attached (ios-080).
    var onReport: (() -> Void)?

    private let card = UIView()
    private let thumbnail = UIImageView()
    /// Over a recording's thumbnail only (ios-126): says "this plays" before it is tapped.
    private let playBadge = UIImageView()
    private let context = UILabel()
    private let meta = UILabel()
    private let reportButton = UIButton(type: .custom)
    private let shareButton = UIButton(type: .custom)
    private let deleteButton = UIButton(type: .custom)
    private let attachedPill = PillLabel()
    private let uploadPill = PillLabel()
    /// Rendered **only** in management mode (ios-084), so the ordinary list stays clean — the one
    /// piece of Android's design that is a rule rather than a look.
    private let selectionCircle = UIView()
    private let selectionTick = UIImageView()
    private var showsSelection = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        card.layer.cornerRadius = OverlayTheme.Radius.large
        card.layer.borderWidth = 1
        contentView.addSubview(card)

        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = OverlayTheme.Radius.small

        context.font = .overlay(ofSize: 13, weight: .medium)
        meta.font = .overlay(ofSize: 11)

        shareButton.setImage(
            OverlayGlyph.share.image(size: CGSize(width: 14, height: 14)), for: .normal
        )
        shareButton.accessibilityLabel = "Share capture"
        shareButton.addTarget(self, action: #selector(handleShare), for: .touchUpInside)

        deleteButton.setImage(
            OverlayGlyph.trash.image(size: CGSize(width: 14, height: 14)), for: .normal
        )
        deleteButton.accessibilityLabel = "Delete capture"
        deleteButton.addTarget(self, action: #selector(handleDelete), for: .touchUpInside)

        reportButton.setImage(
            OverlayGlyph.bug.image(size: CGSize(width: 14, height: 14)), for: .normal
        )
        reportButton.accessibilityLabel = "Report as a bug"
        reportButton.addTarget(self, action: #selector(handleReport), for: .touchUpInside)

        for button in [reportButton, shareButton, deleteButton] {
            button.layer.cornerRadius = OverlayTheme.Radius.medium
            button.layer.borderWidth = 1
        }

        selectionCircle.layer.cornerRadius = 12
        selectionCircle.layer.borderWidth = 1.5
        selectionCircle.isHidden = true
        selectionTick.contentMode = .center
        selectionCircle.addSubview(selectionTick)

        playBadge.image = OverlayGlyph.play.image(size: CGSize(width: 16, height: 16))
        playBadge.tintColor = .white
        playBadge.contentMode = .scaleAspectFit
        playBadge.isHidden = true
        [thumbnail, playBadge, context, meta, reportButton, shareButton, deleteButton, attachedPill,
         uploadPill, selectionCircle].forEach(card.addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func configure(
        with capture: ScreenCapture, theme: OverlayTheme,
        managing: Bool = false, isSelected: Bool = false
    ) {
        showsSelection = managing
        selectionCircle.isHidden = !managing
        selectionCircle.backgroundColor = isSelected ? theme.accent.uiColor : .clear
        selectionCircle.layer.borderColor = (isSelected ? theme.accent : theme.border).uiColor.cgColor
        selectionTick.isHidden = !isSelected
        selectionTick.image = OverlayGlyph.tick.image(size: CGSize(width: 12, height: 12))
        selectionTick.tintColor = theme.textOnAccent.uiColor
        // The per-row actions come *off* during multi-select: "delete" next to a checkbox, with
        // five other rows ticked, does not say which it means.
        shareButton.isHidden = managing
        deleteButton.isHidden = managing
        reportButton.isHidden = managing
        setNeedsLayout()
        configureContent(with: capture, theme: theme)
    }

    private func configureContent(with capture: ScreenCapture, theme: OverlayTheme) {
        card.backgroundColor = theme.surface.uiColor
        card.layer.borderColor = theme.border.uiColor.cgColor
        context.textColor = theme.foreground.uiColor
        meta.textColor = theme.muted.uiColor
        thumbnail.backgroundColor = theme.surfaceRaised.uiColor

        for button in [reportButton, shareButton, deleteButton] {
            button.backgroundColor = theme.surfaceRaised.uiColor
            button.layer.borderColor = theme.border.uiColor.cgColor
        }
        shareButton.tintColor = theme.muted.uiColor
        deleteButton.tintColor = theme.danger.uiColor

        context.text = capture.screenContext
        // A recording also says how long it is (ios-126). Just the length: the play badge already
        // says "video", and the word cost the size its place on a 375 pt row.
        meta.text = ([TrafficRowCell.time.string(from: capture.capturedAt)]
            + (capture.type == .recording ? [CaptureThumbnail.duration(capture)] : [])
            + [CaptureLibraryView.bytes(capture.byteSize)]
        ).joined(separator: " · ")

        // Only shown when true — a "not attached" badge on every row would be noise, and
        // attachment is what protects a capture from eviction (FR-047).
        attachedPill.isHidden = !capture.isAttachedToBug
        if capture.isAttachedToBug {
            attachedPill.setText("IN BUG REPORT")
            attachedPill.apply(foreground: theme.warn, background: theme.warn.withAlpha(0.12))
        }

        // FR-044a in as many words: a capture whose bytes have not reached the desktop is shown
        // as **pending upload**, never as absent and never as though it were already safely
        // stored. `stored` is the desktop's word, so a capture sits at pending until it says so.
        switch capture.uploadState {
        case .deviceOnly:
            uploadPill.isHidden = true
        case .pending:
            uploadPill.isHidden = false
            uploadPill.setText("SENDING")
            uploadPill.apply(foreground: theme.info, background: theme.info.withAlpha(0.12))
        case .stored:
            uploadPill.isHidden = false
            uploadPill.setText("SAVED")
            uploadPill.apply(foreground: theme.success, background: theme.success.withAlpha(0.12))
        }

        // Loaded lazily per row rather than held in memory: a full library is 500 MB of images. A
        // recording's picture is its first frame (ios-126), and it wears a play glyph.
        CaptureThumbnail.load(capture, into: thumbnail)
        playBadge.isHidden = capture.type != .recording
        setNeedsLayout()
    }

    @objc private func handleShare() { onShare?() }
    @objc private func handleDelete() { onDelete?() }
    @objc private func handleReport() { onReport?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 16
        card.frame = contentView.bounds.inset(
            by: UIEdgeInsets(top: 4, left: side, bottom: 4, right: side)
        )

        let inset: CGFloat = 10
        // The circle takes the leading edge and everything shifts right behind it, rather than
        // floating over the thumbnail: a tick drawn on top of a screenshot is unreadable against
        // whatever the tester happened to capture.
        selectionCircle.frame = CGRect(x: inset, y: 32, width: 24, height: 24)
        selectionTick.frame = selectionCircle.bounds
        let contentX = showsSelection ? selectionCircle.frame.maxX + 10 : inset
        thumbnail.frame = CGRect(x: contentX, y: inset, width: 44, height: 60)
        playBadge.frame = CGRect(x: thumbnail.frame.midX - 8, y: thumbnail.frame.midY - 8, width: 16, height: 16)
        let textX = thumbnail.frame.maxX + 12
        let buttonSize: CGFloat = 32
        deleteButton.frame = CGRect(
            x: card.bounds.width - inset - buttonSize, y: 24, width: buttonSize, height: buttonSize
        )
        shareButton.frame = CGRect(
            x: deleteButton.frame.minX - 8 - buttonSize, y: 24, width: buttonSize, height: buttonSize
        )
        reportButton.frame = CGRect(
            x: shareButton.frame.minX - 8 - buttonSize, y: 24, width: buttonSize, height: buttonSize
        )
        // With the buttons hidden the text gets their room back, which is what pays for the circle.
        let textRight = showsSelection ? card.bounds.width - inset : reportButton.frame.minX - 8
        let textWidth = max(0, textRight - textX)
        context.frame = CGRect(x: textX, y: 20, width: textWidth, height: 18)
        meta.frame = CGRect(x: textX, y: 40, width: textWidth, height: 14)
        attachedPill.frame = CGRect(
            x: textX, y: 58, width: min(attachedPill.preferredWidth, textWidth), height: 16
        )
        // Beside the IN BUG REPORT pill when both are shown, in its place when it is not — an attached
        // capture is almost always also pending, so the two share the row.
        let uploadX = attachedPill.isHidden ? textX : attachedPill.frame.maxX + 6
        let uploadWidth = uploadPill.preferredWidth
        uploadPill.frame = CGRect(
            x: uploadX, y: 58, width: min(uploadWidth, max(0, textWidth - (uploadX - textX))),
            height: 16
        )
    }

    // MARK: - Test seams

    var uploadPillTextForTesting: String? { uploadPill.isHidden ? nil : uploadPill.text }
    var isSelectionCircleVisibleForTesting: Bool { !selectionCircle.isHidden }
    var isTickVisibleForTesting: Bool { !selectionTick.isHidden }
    var areRowActionsVisibleForTesting: Bool { !shareButton.isHidden && !deleteButton.isHidden }
    var thumbnailFrameForTesting: CGRect { thumbnail.frame }
    var isPlayBadgeVisibleForTesting: Bool { !playBadge.isHidden }
    var metaTextForTesting: String? { meta.text }
    var thumbnailImageForTesting: UIImage? { thumbnail.image }
}

/// Full-size review of one capture (FR-043's "review"), zoomable (ios-063).
///
/// A screenshot is taken at device resolution and shown shrunk to fit; before this, small text in
/// the capture was unreadable **on the device that took it**, which is most of what a tester wants
/// a screenshot of. Android's viewer pinches 1×–5×, pans, and double-taps to 2.5× — matched here.
///
/// A `UIScrollView` rather than a transform on the image: pinch, pan, bounce-back at the edges and
/// the interaction between them are what `UIScrollView` *is*, and reimplementing them on a
/// `CGAffineTransform` is how the FAB's drag went wrong three times (ios-029 → ios-034).
final class CapturePreviewView: UIView {

    /// Android's range and double-tap target, matched rather than re-picked.
    static let maximumZoom: CGFloat = 5
    static let doubleTapZoom: CGFloat = 2.5

    var onClose: (() -> Void)?

    private let backdrop = UIView()
    private let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let caption = UILabel()
    /// A visible way out (ios-137, the owner's ask): tapping the dark backdrop closes too, but
    /// nothing on screen said so, and a picture zoomed to fill the screen leaves no backdrop.
    private let closeButton = UIButton(type: .custom)

    init() {
        super.init(frame: .zero)
        backdrop.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handleClose))
        )
        addSubview(backdrop)

        imageView.contentMode = .scaleAspectFit
        scroll.addSubview(imageView)
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = CapturePreviewView.maximumZoom
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        // The image area is interactive now, so a tap there must not close the preview — the
        // backdrop around it still does. A tester zooming in and lifting a finger on the image
        // would otherwise lose the screen they were reading.
        scroll.delegate = self
        addSubview(scroll)

        let doubleTap = UITapGestureRecognizer(
            target: self, action: #selector(handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        caption.font = .overlay(ofSize: 11)
        caption.textAlignment = .center
        addSubview(caption)

        closeButton.setImage(OverlayGlyph.close.image(size: CGSize(width: 14, height: 14)), for: .normal)
        closeButton.tintColor = .white
        closeButton.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        closeButton.layer.cornerRadius = 18
        closeButton.accessibilityLabel = "Close preview"
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
        addSubview(closeButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.85)
        caption.textColor = theme.muted.uiColor
    }

    func show(capture: ScreenCapture, theme: OverlayTheme) {
        apply(theme: theme)
        imageView.image = UIImage(contentsOfFile: capture.localPath)
        // **Reset before showing.** Without this the second capture a tester opens inherits the
        // zoom and offset of the first, which reads as the wrong image having been loaded.
        scroll.setZoomScale(1, animated: false)
        scroll.contentOffset = .zero
        caption.text = [
            capture.screenContext,
            TrafficRowCell.time.string(from: capture.capturedAt),
            CaptureLibraryView.bytes(capture.byteSize)
        ].joined(separator: " · ")
        isHidden = false
        setNeedsLayout()
    }

    @objc private func handleClose() { onClose?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds
        let inset: CGFloat = 24
        // Top right, below the status bar; a 36 pt circle. The picture starts under it, so the
        // button never sits on the image's corner (on a phone the safe area pushes it down).
        closeButton.frame = CGRect(
            x: bounds.width - 16 - 36, y: max(safeAreaInsets.top, 20) + 8, width: 36, height: 36
        )
        let top = closeButton.frame.maxY + 12
        scroll.frame = CGRect(
            x: inset, y: top, width: bounds.width - inset * 2,
            height: max(0, bounds.height - top - (inset + 40))
        )
        // At 1× the image fills the scroll view, so `contentSize` follows `zoomScale` and panning
        // becomes available exactly when there is something off-screen to pan to.
        if scroll.zoomScale == 1 {
            imageView.frame = CGRect(origin: .zero, size: scroll.bounds.size)
            scroll.contentSize = scroll.bounds.size
        }
        caption.frame = CGRect(x: inset, y: bounds.height - 56, width: bounds.width - inset * 2, height: 18)
        // Above the image as well, so a zoom cannot cover it.
        bringSubviewToFront(closeButton)
    }

    /// Double-tap toggles: zoomed in goes back to fit, zoomed out goes to Android's 2.5× **centred
    /// on the tap**, which is the point of a double-tap rather than a zoom button.
    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scroll.zoomScale > 1.05 {
            scroll.setZoomScale(1, animated: true)
            return
        }
        let point = gesture.location(in: imageView)
        let target = CapturePreviewView.doubleTapZoom
        let size = CGSize(
            width: scroll.bounds.width / target, height: scroll.bounds.height / target
        )
        scroll.zoom(
            to: CGRect(
                x: point.x - size.width / 2, y: point.y - size.height / 2,
                width: size.width, height: size.height
            ),
            animated: true
        )
    }

    // MARK: - Test seams

    var zoomScaleForTesting: CGFloat { scroll.zoomScale }
    var maximumZoomScaleForTesting: CGFloat { scroll.maximumZoomScale }
    var contentOffsetForTesting: CGPoint { scroll.contentOffset }
    var canPanForTesting: Bool { scroll.contentSize.width > scroll.bounds.width + 0.5 }
    func simulateZoomForTesting(_ scale: CGFloat) {
        scroll.setZoomScale(scale, animated: false)
        scrollViewDidZoom(scroll)
    }
    func simulateDoubleTapForTesting(at point: CGPoint) {
        let gesture = DoubleTapStub(location: point)
        handleDoubleTap(gesture)
    }
    func simulatePanForTesting(to offset: CGPoint) { scroll.contentOffset = offset }
}

// MARK: - Test seams

extension CapturePreviewView {
    var imageForTesting: UIImage? { imageView.image }
    var captionForTesting: String? { caption.text }
    func simulateCloseForTesting() { handleClose() }
    var closeButtonFrameForTesting: CGRect { closeButton.frame }
    var imageFrameForTesting: CGRect { scroll.frame }
    var isCloseButtonVisibleForTesting: Bool { !closeButton.isHidden && closeButton.superview === self }
    func simulateCloseButtonTapForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: closeButton)
    }
}

extension CapturePreviewView: UIScrollViewDelegate {

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    /// Keeps the image centred while it is smaller than the viewport, so zooming out does not
    /// leave it pinned to a corner.
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let extraWidth = max(0, scrollView.bounds.width - scrollView.contentSize.width) / 2
        let extraHeight = max(0, scrollView.bounds.height - scrollView.contentSize.height) / 2
        scrollView.contentInset = UIEdgeInsets(
            top: extraHeight, left: extraWidth, bottom: extraHeight, right: extraWidth
        )
    }
}

/// A `UITapGestureRecognizer` reports its location from a live touch, which cannot be faked. This
/// reports a fixed one so the double-tap's *arithmetic* is testable — the recognizer's own
/// delivery is not, for the reason `OverlayFloatingButton`'s seams already document.
private final class DoubleTapStub: UITapGestureRecognizer {

    private let stubbedLocation: CGPoint

    init(location: CGPoint) {
        stubbedLocation = location
        super.init(target: nil, action: nil)
    }

    override func location(in view: UIView?) -> CGPoint { stubbedLocation }
}

#endif

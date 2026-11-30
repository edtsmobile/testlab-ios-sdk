#if canImport(UIKit)
import UIKit

/// The full-screen record detail (FR-027c for an API record, FR-037a for a log line).
///
/// Presented inside the overlay's own window, over the sheet — like the sort/filter sheet, and for
/// the same reason: there is no host view controller to present from, and reaching for one would
/// put SDK UI in the host's hierarchy (FR-049b, R17).
///
/// Sections follow `design/mobile-sdk-qa.html`'s detail page: a header with method/path and
/// status, then General / Request / Response / cURL tabs for a request, each section separately
/// copyable, with in-body search and match navigation.
final class RecordDetailView: UIView {

    /// What is being shown. Two very different records share this screen because they share its
    /// chrome — a header, copyable sections, and a search bar.
    enum Subject {
        case request(TrafficRequest)
        case log(AppLogEvent)
    }

    enum Tab: String, CaseIterable {
        case general = "General"
        case request = "Request"
        case response = "Response"
        case curl = "cURL"
    }

    var onClose: (() -> Void)?
    /// Handed the text to share, so the controller can present a share sheet from itself.
    var onShare: ((String) -> Void)?
    /// Handed a drawn image body to share (ios-145), for the same reason.
    var onShareImage: ((UIImage) -> Void)?
    /// A short confirmation for the controller to show, such as a copied image URL (ios-171).
    var onToast: ((String) -> Void)?
    /// Handed an image's URL to open outside the overlay (ios-171): only the controller may
    /// reach for the application.
    var onOpenURL: ((String) -> Void)?

    /// One response picture, large (ios-171), over this screen while it is open.
    private var imagePreview: ImagePreviewSheet?

    private let subject: Subject
    /// The action this record is attributed to, resolved by the presenter from the record's own
    /// source (ios-049). `nil` when the record is unattributed *or* when the action is no longer
    /// in that source — two different states, and the Action row says which.
    private let action: UserAction?
    private var theme: OverlayTheme
    private(set) var tab: Tab = .general

    private let header = UIView()
    private let backButton = OverlayHeaderChip(kind: .back)
    private let title = UILabel()
    private let subtitle = UILabel()
    private let statusBadge = PillLabel()
    /// The whole transaction as Markdown, for a ticket (ios-085) — a request only, because a log
    /// line has no transaction to share. Its sibling in the cURL section stays the cURL.
    private let shareButton = UIButton(type: .custom)
    private let tabBar = UIView()
    private var tabButtons: [Tab: UIButton] = [:]
    private let tabIndicator = UIView()
    private let scroll = UIScrollView()
    /// A plain container, **not** a `UIStackView`: everything in this SDK's overlay lays out by
    /// explicit frames, and a stack view silently overrides the frames its arranged subviews are
    /// given. Mixing the two made sections full-bleed instead of inset and left `contentSize`
    /// describing a layout that was never used.
    private let content = UIView()

    private let searchBar = UIView()
    private let searchField = UITextField()
    private let previousButton = UIButton(type: .custom)
    private let nextButton = UIButton(type: .custom)
    private let matchLabel = UILabel()

    private var sections: [DetailSectionView] = []
    private(set) var search = DetailTextSearch()
    /// Every searchable section on the current tab, with where each one's text starts inside the
    /// combined string the search runs over. One search bar at the top of a screen means "find this
    /// on this screen" — before ios-047 it meant "find this in the last section", which made the
    /// header table searchable in name only whenever a body existed beside it.
    private var searchableSections: [(section: DetailSectionView, start: Int)] = []
    private var searchText = ""

    /// Set when a copy happens, so a test can assert what reached the pasteboard without
    /// reading the real one (which is shared with the host device and slow to poll).
    private(set) var lastCopiedText: String?

    init(subject: Subject, action: UserAction? = nil, theme: OverlayTheme) {
        self.subject = subject
        self.action = action
        self.theme = theme
        super.init(frame: .zero)
        build()
        apply(theme: theme)
        rebuildContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    // MARK: - Building

    private func build() {
        backButton.addTarget(self, action: #selector(handleBack), for: .touchUpInside)

        title.font = UIFont.overlay(ofSize: 15, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        subtitle.font = .overlay(ofSize: 11)

        shareButton.setImage(OverlayGlyph.share.image(size: CGSize(width: 16, height: 16)), for: .normal)
        shareButton.accessibilityLabel = "Share transaction"
        shareButton.addTarget(self, action: #selector(handleShareTransaction), for: .touchUpInside)
        shareButton.layer.cornerRadius = 16
        shareButton.layer.borderWidth = 1
        // A log line has no transaction. Absent rather than disabled — FR-050b's rule, the same
        // one that keeps a visible-but-inert recording control off the overlay.
        shareButton.isHidden = !isRequest

        [backButton, title, subtitle, statusBadge, shareButton].forEach(header.addSubview)
        addSubview(header)

        if isRequest {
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
        }

        searchField.font = .overlay(ofSize: 13)
        searchField.borderStyle = .none
        searchField.autocorrectionType = .no
        searchField.autocapitalizationType = .none
        searchField.clearButtonMode = .whileEditing
        searchField.layer.cornerRadius = OverlayTheme.Radius.medium
        searchField.layer.borderWidth = 1
        searchField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        searchField.leftViewMode = .always
        searchField.addTarget(self, action: #selector(handleSearchChanged), for: .editingChanged)

        previousButton.setTitle("▲", for: .normal)
        previousButton.addTarget(self, action: #selector(handlePrevious), for: .touchUpInside)
        previousButton.accessibilityLabel = "Previous match"
        nextButton.setTitle("▼", for: .normal)
        nextButton.addTarget(self, action: #selector(handleNext), for: .touchUpInside)
        nextButton.accessibilityLabel = "Next match"
        for button in [previousButton, nextButton] {
            button.titleLabel?.font = .overlay(ofSize: 11, weight: .bold)
            button.layer.cornerRadius = OverlayTheme.Radius.small
            button.layer.borderWidth = 1
        }
        matchLabel.font = UIFont.overlayMono(ofSize: 11, weight: .regular)
        matchLabel.textAlignment = .center

        [searchField, previousButton, nextButton, matchLabel].forEach(searchBar.addSubview)
        addSubview(searchBar)

        scroll.addSubview(content)
        scroll.keyboardDismissMode = .onDrag
        addSubview(scroll)
    }

    private var isRequest: Bool {
        if case .request = subject { return true }
        return false
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.background.uiColor
        header.backgroundColor = theme.surface.uiColor
        tabBar.backgroundColor = theme.surface.uiColor
        tabIndicator.backgroundColor = theme.accent.uiColor
        backButton.apply(theme: theme)
        shareButton.tintColor = theme.foreground.uiColor
        shareButton.backgroundColor = theme.surfaceRaised.uiColor
        shareButton.layer.borderColor = theme.border.uiColor.cgColor
        title.textColor = theme.foreground.uiColor
        subtitle.textColor = theme.muted.uiColor
        matchLabel.textColor = theme.muted.uiColor

        searchBar.backgroundColor = theme.background.uiColor
        searchField.backgroundColor = theme.surface.uiColor
        searchField.textColor = theme.foreground.uiColor
        searchField.layer.borderColor = theme.border.uiColor.cgColor
        KeyboardDoneBar.dress(searchField, theme: theme)
        for button in [previousButton, nextButton] {
            button.setTitleColor(theme.muted.uiColor, for: .normal)
            button.backgroundColor = theme.surface.uiColor
            button.layer.borderColor = theme.border.uiColor.cgColor
        }
        updateTabAppearance()
        sections.forEach { $0.apply(theme: theme) }
        imagePreview?.apply(theme: theme)
    }

    // MARK: - Content

    private func rebuildContent() {
        sections.forEach { $0.removeFromSuperview() }
        sections = []
        searchableSections = []
        searchText = ""

        switch subject {
        case .request(let request):
            configureHeader(for: request)
            buildRequestSections(request)
        case .log(let event):
            configureHeader(for: event)
            buildLogSections(event)
        }

        sections.forEach(content.addSubview)
        // **Every** searchable section on the tab, in the order they are read, joined into one
        // string so a single counter ("3/17") spans the screen the search bar sits on. Headers
        // first, then the body: ▼ walks down the page.
        var combined = ""
        for section in sections where section.isSearchable {
            guard let text = section.rawText else { continue }
            if !combined.isEmpty { combined += "\n" }
            searchableSections.append((section, combined.count))
            combined += text
        }
        searchText = combined
        searchBar.isHidden = searchableSections.isEmpty
        search = DetailTextSearch(text: combined, query: searchField.text ?? "")
        refreshSearchUI()
        setNeedsLayout()
    }

    private func configureHeader(for request: TrafficRequest) {
        title.text = "\(request.method.uppercased()) \(request.displayURL)"
        var parts = [TrafficRowCell.time.string(from: request.startedAt)]
        if let duration = request.durationMs { parts.append("\(duration) ms") }
        if let size = request.responseSizeBytes { parts.append(RecordDetailView.byteCount(size)) }
        subtitle.text = parts.joined(separator: " · ")

        switch request.outcome {
        case .inProgress:
            statusBadge.setText("···")
            statusBadge.apply(foreground: theme.muted, background: theme.surfaceRaised)
        case .success(let code):
            statusBadge.setText("\(code)")
            statusBadge.apply(foreground: theme.success, background: theme.success.withAlpha(0.12))
        case .failure(let code, _):
            statusBadge.setText(code.map(String.init) ?? "ERR")
            statusBadge.apply(foreground: theme.danger, background: theme.danger.withAlpha(0.12))
        }
    }

    private func configureHeader(for event: AppLogEvent) {
        title.text = event.tag
        subtitle.text = [
            TrafficRowCell.time.string(from: event.loggedAt), event.source.rawValue
        ].joined(separator: " · ")
        let levelColour = LogRowCell.levelColor(for: event.level, theme: theme)
        statusBadge.setText(event.level.rawValue.uppercased())
        statusBadge.apply(foreground: levelColour, background: levelColour.withAlpha(0.12))
    }

    private func buildRequestSections(_ request: TrafficRequest) {
        switch tab {
        case .general:
            var rows: [(String, String)] = [
                ("Request URL", request.url),
                ("Request Method", request.method.uppercased()),
                ("Status", request.outcome.statusCode.map(String.init) ?? "in progress")
            ]
            if let duration = request.durationMs { rows.append(("Duration", "\(duration) ms")) }
            if let size = request.responseSizeBytes {
                rows.append(("Response Size", RecordDetailView.byteCount(size)))
            }
            if let error = request.error, !error.isEmpty { rows.append(("Error", error)) }
            rows.append(("Action", actionText(for: request.actionId)))
            if let screen = actionScreenContext { rows.append(("Screen", screen)) }
            // An image response is shown here too, above the metadata, as Android's
            // `GeneralDetails` does (ios-146): the first thing a tester opening an image request
            // wants to know is which image it was. The same section as the Response tab's.
            if let image = Self.imageBody(for: request) {
                let preview = DetailSectionView(
                    title: "Response Image", imageBody: image,
                    caption: Self.bodyText(request.responseBodyPreview),
                    theme: theme, onCopy: { [weak self] in self?.copy($0) },
                    onShare: { [weak self] in self?.onShareImage?($0) },
                    onOpen: { [weak self] in self?.presentImagePreview(url: request.url, image: image) }
                )
                preview.imageView?.isAccessibilityElement = true
                preview.imageView?.accessibilityLabel = "Response image preview"
                sections.append(preview)
            }
            sections.append(DetailSectionView(
                title: "General", rows: rows, theme: theme, onCopy: { [weak self] in self?.copy($0) }
            ))

        case .request:
            sections.append(DetailSectionView(
                title: "Headers", headerRows: Self.headerRows(request.requestHeaders),
                theme: theme, onCopy: { [weak self] in self?.copy($0) }
            ))
            sections.append(DetailSectionView(
                title: "Body",
                monospacedText: Self.bodyText(Self.fullBody(for: request, part: .request) ?? request.requestBodyPreview),
                searchable: request.requestBodyPreview != nil,
                theme: theme, onCopy: { [weak self] in self?.copy($0) }
            ))

        case .response:
            sections.append(DetailSectionView(
                title: "Headers", headerRows: Self.headerRows(request.responseHeaders ?? [:]),
                theme: theme, onCopy: { [weak self] in self?.copy($0) }
            ))
            // An image body is **drawn** when its bytes were kept (ios-045). The preview string
            // stays exactly what it was — `<8090 bytes, not UTF-8>` is still the truth about the
            // text, and it is what a copy puts in a ticket; only what is on screen changes.
            if let image = Self.imageBody(for: request) {
                sections.append(DetailSectionView(
                    title: "Body", imageBody: image,
                    caption: Self.bodyText(request.responseBodyPreview),
                    theme: theme, onCopy: { [weak self] in self?.copy($0) },
                    onShare: { [weak self] in self?.onShareImage?($0) },
                    onOpen: { [weak self] in self?.presentImagePreview(url: request.url, image: image) }
                ))
            } else {
                let body = Self.fullBody(for: request, part: .response) ?? request.responseBodyPreview
                // The pictures the body links to, above it, as Android lists them (ios-171).
                // Found in the body as shown, which is the whole one when it was kept (ios-147),
                // so no link past the 8 KB preview is missed.
                let imageURLs = ResponseImageURLs.extract(from: body)
                if !imageURLs.isEmpty {
                    sections.append(DetailSectionView(
                        title: "Images on Response Body (\(imageURLs.count))", imageURLs: imageURLs,
                        theme: theme, onCopy: { [weak self] in self?.copy($0) },
                        onSelect: { [weak self] in self?.presentImagePreview(url: $0, image: nil) }
                    ))
                }
                sections.append(DetailSectionView(
                    title: "Body",
                    monospacedText: Self.bodyText(body),
                    searchable: request.responseBodyPreview != nil,
                    theme: theme, onCopy: { [weak self] in self?.copy($0) }
                ))
            }

        case .curl:
            let fullRequestBody = Self.fullBody(for: request, part: .request)
            let command = CurlCommand.build(for: request, body: fullRequestBody)
            let section = DetailSectionView(
                title: "cURL Command", monospacedText: command, searchable: false,
                theme: theme, onCopy: { [weak self] in self?.copy($0) }
            )
            // Said plainly rather than presenting a length-limited body as complete.
            var notes: [String] = []
            if CurlCommand.bodyIsTruncated(in: request, fullBody: fullRequestBody) {
                notes.append("The body is a preview and may be truncated.")
            }
            section.setFootnote(notes.joined(separator: " "))
            sections.append(section)
            sections.append(DetailActionsView(
                theme: theme,
                onCopy: { [weak self] in self?.copy(command) },
                onShare: { [weak self] in self?.onShare?(command) }
            ))
        }
    }

    private func buildLogSections(_ event: AppLogEvent) {
        sections.append(DetailSectionView(
            title: "Log", rows: [
                ("Level", event.level.rawValue),
                ("Tag", event.tag),
                ("Source", event.source.rawValue),
                ("Time", TrafficRowCell.time.string(from: event.loggedAt)),
                ("Action", actionText(for: event.actionId))
            ] + (actionScreenContext.map { [("Screen", $0)] } ?? []),
            theme: theme, onCopy: { [weak self] in self?.copy($0) }
        ))
        // FR-037a: the complete message, never truncated. The list row shows two lines; this is
        // the screen that requirement is about.
        sections.append(DetailSectionView(
            title: "Message", monospacedText: event.message, searchable: true,
            theme: theme, onCopy: { [weak self] in self?.copy($0) }
        ))
    }

    /// What the Action row says (ios-049).
    ///
    /// It used to print the raw `actionId` UUID — a value that is in no other view, that a tester
    /// cannot match to anything on screen, and that the grouped list has had a human label for
    /// since ios-011. Same action, two vocabularies, and the one shown here was the unusable one.
    ///
    /// Three states, deliberately distinct:
    ///
    /// - **no `actionId`** — genuinely unattributed (FR-039c), the same word the grouped view
    ///   heads its catch-all group with.
    /// - **resolved** — the action's label, exactly as the group header spells it.
    /// - **`actionId` but no action** — attributed to something this source no longer holds. It
    ///   must not read "Unattributed": that is a claim about the *capture*, and saying it here
    ///   would send a tester looking for an attribution bug that did not happen. The id's prefix
    ///   is kept so two such records can still be told apart.
    private func actionText(for actionId: UUID?) -> String {
        guard let actionId = actionId else { return "Unattributed" }
        if let action = action { return action.label }
        return "Evicted action (\(actionId.uuidString.prefix(8)))"
    }

    /// Where the interaction happened, on its own row when the action is known.
    ///
    /// The group header carries this for a stated reason — two taps on the same control name in
    /// different screens are otherwise indistinguishable — and that reason does not weaken on a
    /// screen showing one record. Omitted rather than shown empty when the action has no context.
    private var actionScreenContext: String? {
        guard let context = action?.screenContext, !context.isEmpty else { return nil }
        return context
    }

    /// A body as it should read on screen: JSON re-indented, anything else verbatim (ios-048).
    ///
    /// The *display* is what changes. The captured `responseBodyPreview` on the model is
    /// untouched, so the cURL export, the desktop stream and a crash report's embedded window all
    /// still carry exactly what the app received — and because the re-indent is whitespace-only,
    /// what is on screen says the same thing as what was captured.
    ///
    /// Search follows the screen: `DetailSectionView` holds this string as its `rawText`, so a
    /// match count and the ▲/▼ stepping are computed over the text the tester is actually
    /// looking at rather than over a one-line version of it they cannot see.
    private static func bodyText(_ preview: String?) -> String {
        guard let preview = preview else { return "(no body)" }
        return JSONBeautifier.pretty(preview)
    }

    /// Sorted `(name, value)` pairs for the headers table (ios-046).
    ///
    /// Sorted, not in arrival order: `[String: String]` has no order to preserve — the dictionary
    /// already lost it — so alphabetical is the only stable answer, and it is what the monospaced
    /// block this replaced emitted. A tester comparing two captures side by side needs the same
    /// header on the same line in both.
    private static func headerRows(_ headers: [String: String]) -> [(String, String)] {
        headers.keys.sorted().map { ($0, headers[$0] ?? "") }
    }

    /// Kept as a name callers already use; the implementation is `TransactionShareReport`'s, so
    /// the screen and a report shared from it can never disagree (ios-085).
    static func byteCount(_ bytes: Int) -> String { TransactionShareReport.byteCount(bytes) }

    // MARK: - Copy

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        lastCopiedText = text
    }

    // MARK: - Image preview (ios-171)

    private func presentImagePreview(url: String, image: UIImage?) {
        guard imagePreview == nil else { return }
        searchField.resignFirstResponder()
        let sheet = ImagePreviewSheet(url: url, image: image, theme: theme)
        sheet.onClose = { [weak self] in self?.dismissImagePreview() }
        sheet.onShareImage = { [weak self] in self?.onShareImage?($0) }
        sheet.onShareText = { [weak self] in self?.onShare?($0) }
        sheet.onCopyURL = { [weak self] in
            self?.copy($0)
            // Android's `copyToClipboard` wording for the same button.
            self?.onToast?("Image URL copied to clipboard")
        }
        sheet.onOpenURL = { [weak self] in self?.onOpenURL?($0) }
        sheet.frame = bounds
        addSubview(sheet)
        imagePreview = sheet
    }

    private func dismissImagePreview() {
        imagePreview?.removeFromSuperview()
        imagePreview = nil
    }

    // MARK: - Search

    @objc private func handleSearchChanged() {
        search.update(query: searchField.text ?? "")
        refreshSearchUI()
    }

    @objc private func handlePrevious() {
        search.retreat()
        refreshSearchUI()
    }

    @objc private func handleNext() {
        search.advance()
        refreshSearchUI()
    }

    private func refreshSearchUI() {
        matchLabel.text = search.positionLabel ?? (search.query.isEmpty ? "" : "no matches")
        previousButton.isEnabled = search.hasMatches
        nextButton.isEnabled = search.hasMatches
        previousButton.alpha = search.hasMatches ? 1 : 0.4
        nextButton.alpha = search.hasMatches ? 1 : 0.4
        // Each section is handed the matches that fall inside its own slice, rebased to its own
        // text — a section highlighting an offset that belongs to its neighbour would point at the
        // wrong characters, which is worse than not highlighting at all.
        for entry in searchableSections {
            guard let text = entry.section.rawText else { continue }
            let start = entry.start
            let end = start + text.count
            func rebase(_ range: Range<String.Index>) -> Range<String.Index>? {
                let low = searchText.distance(from: searchText.startIndex, to: range.lowerBound)
                let high = searchText.distance(from: searchText.startIndex, to: range.upperBound)
                guard low >= start, high <= end else { return nil }
                let l = text.index(text.startIndex, offsetBy: low - start)
                let h = text.index(text.startIndex, offsetBy: high - start)
                return l..<h
            }
            entry.section.highlight(
                matches: search.matches.compactMap(rebase),
                current: search.currentMatch.flatMap(rebase),
                theme: theme
            )
        }
    }

    // MARK: - Tabs

    @objc private func handleTabTap(_ sender: UIButton) {
        guard let tapped = tabButtons.first(where: { $0.value === sender })?.key else { return }
        select(tapped)
    }

    func select(_ tab: Tab) {
        guard tab != self.tab, isRequest else { return }
        self.tab = tab
        // The search is per-section; carrying a query across tabs would show a match count for
        // text the tester can no longer see.
        searchField.text = ""
        updateTabAppearance()
        rebuildContent()
    }

    private func updateTabAppearance() {
        for (candidate, button) in tabButtons {
            button.setTitleColor(
                candidate == tab ? theme.accent.uiColor : theme.muted.uiColor, for: .normal
            )
        }
    }

    @objc private func handleBack() {
        searchField.resignFirstResponder()
        onClose?()
    }

    /// The transaction, not the cURL — see `TransactionShareReport`. The action label is taken
    /// from the same resolved `action` the General tab's Action row uses, rather than re-derived
    /// here: two places deriving the same label is how they drift apart (ios-049).
    @objc private func handleShareTransaction() {
        guard case .request(let request) = subject else { return }
        onShare?(TransactionShareReport.build(request: request, actionLabel: action?.label))
    }

    /// The header's share affordance, for tests: the overlay is not scriptable, so presence and
    /// placement are asserted directly rather than tapped.
    var shareButtonIsVisibleForTesting: Bool { !shareButton.isHidden }
    /// The cURL tab's own Copy/Share pair, so a test can prove it still means the cURL.
    var actionsViewForTesting: DetailActionsView? {
        sections.compactMap { $0 as? DetailActionsView }.first
    }
    var shareButtonFrameForTesting: CGRect { shareButton.frame }
    var statusBadgeFrameForTesting: CGRect { statusBadge.frame }

    /// Drives the header's share button from a test — the overlay is not scriptable.
    func simulateShareTransactionForTesting() { handleShareTransaction() }

    // MARK: - Layout

    /// The kept bytes as a picture, or `nil` — which is every body that is text, every one whose
    /// bytes were evicted, and every one captured before ios-045.
    ///
    /// **Asks the store rather than reading the model**, which is the whole point of the
    /// mechanism: `APILogEvent` crosses the wire inside `crash_report`, and carrying bytes on it
    /// would have made this a cross-project contract change instead of an iOS-local one.
    /// The whole body, when it was longer than its preview and kept on disk (ios-147): what the
    /// detail shows, beautifies and builds cURL from. `nil` means the preview is already whole.
    static func fullBody(for request: TrafficRequest, part: BinaryBodyStore.Part) -> String? {
        TestlabSDKCore.shared.deviceStore?.binaryBodies.text(forRequestId: request.requestId, part: part)
    }

    static func imageBody(for request: TrafficRequest) -> UIImage? {
        guard let data = TestlabSDKCore.shared.deviceStore?
            .binaryBodies.data(forRequestId: request.requestId) else { return nil }
        return UIImage(data: data)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 16
        let top = safeAreaInsets.top

        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top + 56)
        backButton.layout(leadingIn: bounds, x: 9, y: top + 13)
        // The share button takes the trailing edge and the badge sits inboard of it; on a log
        // record the button is hidden and the badge keeps the edge to itself.
        shareButton.frame = CGRect(x: bounds.width - side - 32, y: top + 13, width: 32, height: 32)
        let badgeRight = shareButton.isHidden ? bounds.width - side : shareButton.frame.minX - 8
        statusBadge.frame = CGRect(
            x: badgeRight - statusBadge.preferredWidth, y: top + 18,
            width: statusBadge.preferredWidth, height: 20
        )
        let titleX = backButton.frame.maxX + 6
        let titleWidth = max(0, statusBadge.frame.minX - 8 - titleX)
        title.frame = CGRect(x: titleX, y: top + 10, width: titleWidth, height: 20)
        subtitle.frame = CGRect(x: titleX, y: top + 32, width: titleWidth, height: 14)

        var y = header.frame.maxY
        if isRequest {
            tabBar.frame = CGRect(x: 0, y: y, width: bounds.width, height: 36)
            let tabWidth = bounds.width / CGFloat(Tab.allCases.count)
            for (index, tab) in Tab.allCases.enumerated() {
                tabButtons[tab]?.frame = CGRect(
                    x: CGFloat(index) * tabWidth, y: 0, width: tabWidth, height: 34
                )
            }
            let selected = CGFloat(Tab.allCases.firstIndex(of: tab) ?? 0)
            tabIndicator.frame = CGRect(x: selected * tabWidth, y: 34, width: tabWidth, height: 2)
            y = tabBar.frame.maxY
        }

        if searchBar.isHidden {
            searchBar.frame = CGRect(x: 0, y: y, width: bounds.width, height: 0)
        } else {
            searchBar.frame = CGRect(x: 0, y: y + 8, width: bounds.width, height: 34)
            let stepper: CGFloat = 30
            nextButton.frame = CGRect(x: bounds.width - side - stepper, y: 0, width: stepper, height: 34)
            previousButton.frame = CGRect(x: nextButton.frame.minX - 6 - stepper, y: 0, width: stepper, height: 34)
            matchLabel.frame = CGRect(x: previousButton.frame.minX - 6 - 64, y: 0, width: 64, height: 34)
            searchField.frame = CGRect(x: side, y: 0, width: max(0, matchLabel.frame.minX - 8 - side), height: 34)
            y = searchBar.frame.maxY
        }

        scroll.frame = CGRect(x: 0, y: y + 8, width: bounds.width, height: max(0, bounds.height - y - 8))

        var contentHeight: CGFloat = 0
        for section in sections {
            let height = section.height(forWidth: bounds.width - side * 2)
            section.frame = CGRect(x: side, y: contentHeight, width: bounds.width - side * 2, height: height)
            contentHeight += height + 12
        }
        content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: contentHeight)
        scroll.contentSize = CGSize(width: bounds.width, height: contentHeight + 24)
        imagePreview?.frame = bounds
    }

    // MARK: - Test seams
    /// The shared header chip (ios-091), so a test can compare it against the other screens'.
    var headerChipForTesting: OverlayHeaderChip? { backButton }


    func simulateBackForTesting() { handleBack() }
    func simulateTabTapForTesting(_ tab: Tab) {
        guard let button = tabButtons[tab] else { return }
        OverlaySheetView.invokeTouchUpInsideForTesting(on: button)
    }
    func simulateSearchForTesting(_ text: String) {
        searchField.text = text
        handleSearchChanged()
    }
    func simulateNextMatchForTesting() { handleNext() }
    func simulatePreviousMatchForTesting() { handlePrevious() }
    var matchLabelTextForTesting: String? { matchLabel.text }
    var sectionTitlesForTesting: [String] { sections.compactMap { $0.sectionTitle } }
    func sectionForTesting(_ title: String) -> DetailSectionView? {
        sections.first { $0.sectionTitle == title }
    }
    var actionsSectionForTesting: DetailActionsView? {
        sections.compactMap { $0 as? DetailActionsView }.first
    }
    func copyForTesting(_ text: String) { copy(text) }
    var imagePreviewForTesting: ImagePreviewSheet? { imagePreview }
}

#endif

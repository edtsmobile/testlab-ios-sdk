#if canImport(UIKit)
import UIKit

/// The design's `sf-sheet`: endpoint/tag chips, sort order, and a status/level row, over a
/// backdrop (FR-027b's sort-order control and endpoint/tag + status filters).
///
/// Presented inside the overlay's own window, above the inspector — never as a `UIViewController`
/// presentation on the host, which would need a host view controller to present *from* and break
/// FR-049b.
final class InspectorSortFilterSheet: UIView {

    private let backdrop = UIView()
    private let panel = UIView()
    private let handle = UIView()
    private let title = UILabel()
    private let resetButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .custom)

    private let groupLabel = UILabel()
    private let groupChips = ChipRow()
    /// Shown in the chip row's place when the tab has nothing to group by (ios-052). A lone "All"
    /// chip is worse than a sentence: it offers a choice between one thing and implies the others
    /// are hiding somewhere.
    private let emptyGroupLabel = UILabel()
    private let sortLabel = UILabel()
    private let sortRow = ChipRow()
    private let filterLabel = UILabel()
    private let filterRow = ChipRow()

    private var theme: OverlayTheme
    private let tab: InspectorView.Tab

    private var trafficQuery: TrafficQuery
    private var logQuery: LogQuery
    private let endpoints: [String]
    private let tags: [String]

    /// Emitted live — the design's sheet has an "Apply" button, but applying as you tap lets the
    /// tester see the list narrow behind the sheet, which is the whole point of a filter.
    var onChange: ((TrafficQuery, LogQuery) -> Void)?
    var onClose: (() -> Void)?

    init(
        tab: InspectorView.Tab,
        trafficQuery: TrafficQuery,
        logQuery: LogQuery,
        endpoints: [String],
        tags: [String],
        theme: OverlayTheme
    ) {
        self.tab = tab
        self.trafficQuery = trafficQuery
        self.logQuery = logQuery
        self.endpoints = endpoints
        self.tags = tags
        self.theme = theme
        super.init(frame: .zero)
        build()
        apply(theme: theme)
        rebuildChips()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private func build() {
        backdrop.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handleClose))
        )
        addSubview(backdrop)

        panel.layer.cornerRadius = OverlayTheme.Radius.extraLarge
        panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        panel.layer.borderWidth = 1
        addSubview(panel)

        handle.layer.cornerRadius = 2.5
        title.text = "Filter & Sort"
        title.font = .overlay(ofSize: 14, weight: .semibold)

        resetButton.setTitle("Reset", for: .normal)
        resetButton.titleLabel?.font = .overlay(ofSize: 12, weight: .medium)
        resetButton.addTarget(self, action: #selector(handleReset), for: .touchUpInside)

        closeButton.setImage(OverlayGlyph.close.image(size: CGSize(width: 12, height: 12)), for: .normal)
        closeButton.accessibilityLabel = "Close filters"
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

        for label in [groupLabel, sortLabel, filterLabel] {
            label.font = .overlay(ofSize: 10, weight: .semibold)
        }
        // One grouping value and one categorical filter per tab: endpoint/status, tag/level.
        switch tab {
        case .network: groupLabel.text = "ENDPOINT"; filterLabel.text = "STATUS"
        case .logs:    groupLabel.text = "TAG";      filterLabel.text = "LEVEL"
        }
        sortLabel.text = "SORT BY TIME"

        // No Apply button (ios-118). Filtering is live as the tester taps, so the design's
        // `.sf-apply` only closed the sheet. Android's `b80df5c` dropped its Apply too, leaving
        // Reset and close, which is this sheet now.

        [handle, title, resetButton, closeButton,
         groupLabel, groupChips, emptyGroupLabel, sortLabel, sortRow, filterLabel, filterRow]
            .forEach(panel.addSubview)
        // Android's voice for this state — a centred mono line, the shape ios-051 settled on for
        // "nothing here yet" rather than the illustrated card the library tabs use.
        emptyGroupLabel.font = UIFont.overlayMono(ofSize: 12, weight: .regular)
        emptyGroupLabel.textAlignment = .center
        emptyGroupLabel.numberOfLines = 0
        emptyGroupLabel.isHidden = true
    }

    private func apply(theme: OverlayTheme) {
        self.theme = theme
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        panel.backgroundColor = theme.background.uiColor
        panel.layer.borderColor = theme.borderHigh.uiColor.cgColor
        handle.backgroundColor = theme.borderHigh.uiColor
        title.textColor = theme.foreground.uiColor
        resetButton.setTitleColor(theme.accent.uiColor, for: .normal)
        closeButton.tintColor = theme.muted.uiColor
        [groupLabel, sortLabel, filterLabel].forEach { $0.textColor = theme.muted.uiColor }
        emptyGroupLabel.textColor = theme.muted.uiColor
    }

    // MARK: - Chips

    private func rebuildChips() {
        let groupValues: [String]
        let selectedGroup: String?
        switch tab {
        case .network: groupValues = endpoints; selectedGroup = trafficQuery.endpoint
        case .logs:    groupValues = tags;      selectedGroup = logQuery.tag
        }
        // **Nothing to group by is a state, not an empty row.** Android says so out loud in its
        // endpoint picker; iOS rendered a single "All" chip, which reads as a filter that exists
        // and is doing nothing. Android's second string — "No endpoints matched." — belongs to the
        // search field *inside* its picker, and is deliberately not ported: this chip row has no
        // search, so the state it names cannot happen here.
        let isEmpty = groupValues.isEmpty
        groupChips.isHidden = isEmpty
        emptyGroupLabel.isHidden = !isEmpty
        if isEmpty {
            switch tab {
            // Android's wording (ios-118); endpoint follows its host and tag lines.
            case .network:
                emptyGroupLabel.text = "No endpoints to filter yet. Make network requests in the app to fill this in."
            case .logs:
                emptyGroupLabel.text = "No tags to filter yet. Use the app to generate logs."
            }
        }
        groupChips.configure(
            items: [ChipRow.Item(id: nil, title: "All")]
                + groupValues.map { ChipRow.Item(id: $0, title: $0) },
            selectedId: selectedGroup,
            theme: theme
        ) { [weak self] id in
            guard let self = self else { return }
            switch self.tab {
            case .network: self.trafficQuery.endpoint = id
            case .logs:    self.logQuery.tag = id
            }
            self.emit()
        }

        let order: InspectorSortOrder
        switch tab {
        case .network: order = trafficQuery.sortOrder
        case .logs:    order = logQuery.sortOrder
        }
        sortRow.configure(
            items: [
                ChipRow.Item(
                    id: InspectorSortOrder.newestFirst.rawValue, title: "↓ Newest first"
                ),
                ChipRow.Item(
                    id: InspectorSortOrder.oldestFirst.rawValue, title: "↑ Oldest first"
                )
            ],
            selectedId: order.rawValue,
            theme: theme
        ) { [weak self] id in
            guard let self = self, let id = id,
                  let order = InspectorSortOrder(rawValue: id) else { return }
            switch self.tab {
            case .network: self.trafficQuery.sortOrder = order
            case .logs:    self.logQuery.sortOrder = order
            }
            self.emit()
        }

        switch tab {
        case .network:
            filterRow.configure(
                items: TrafficStatusFilter.allCases.map {
                    // `.sf-status-btn.sf-err.active { background: var(--danger) }` — the error
                    // chip gets its own active colour, not the row's default accent.
                    ChipRow.Item(
                        id: $0.rawValue, title: $0.title,
                        activeColor: $0 == .errors ? theme.danger : nil
                    )
                },
                selectedId: trafficQuery.status.rawValue,
                theme: theme
            ) { [weak self] id in
                guard let self = self, let id = id,
                      let status = TrafficStatusFilter(rawValue: id) else { return }
                self.trafficQuery.status = status
                self.emit()
            }

        case .logs:
            filterRow.configure(
                items: [ChipRow.Item(id: nil, title: "All")]
                    + AppLogEvent.Level.allCases.map {
                        ChipRow.Item(id: $0.rawValue, title: $0.rawValue.capitalized)
                    },
                selectedId: logQuery.level?.rawValue,
                theme: theme
            ) { [weak self] id in
                guard let self = self else { return }
                self.logQuery.level = id.flatMap(AppLogEvent.Level.init(rawValue:))
                self.emit()
            }
        }
        setNeedsLayout()
    }

    private func emit() {
        onChange?(trafficQuery, logQuery)
        rebuildChips()
    }

    @objc private func handleReset() {
        // Search text is **not** reset: it lives in the toolbar, not in this sheet, and clearing
        // a field the tester can still see from a button they cannot would read as a bug.
        switch tab {
        case .network:
            let search = trafficQuery.searchText
            trafficQuery = TrafficQuery()
            trafficQuery.searchText = search
        case .logs:
            let search = logQuery.searchText
            logQuery = LogQuery()
            logQuery.searchText = search
        }
        emit()
    }

    @objc private func handleClose() {
        onClose?()
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds

        let side: CGFloat = 16
        let width = bounds.width - side * 2

        groupChips.layoutRows(width: width)
        sortRow.layoutRows(width: width)
        filterRow.layoutRows(width: width)

        // Below the title row (handle at 8, title 18…38), not overlapping it.
        var y: CGFloat = 54
        let labelHeight: CGFloat = 14

        groupLabel.frame = CGRect(x: side, y: y, width: width, height: labelHeight)
        y += labelHeight + 6
        if groupChips.isHidden {
            // Sized to the sentence, which wraps to two lines on a phone since ios-118.
            let fitted = emptyGroupLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            let height = max(32, ceil(fitted.height) + 8)
            emptyGroupLabel.frame = CGRect(x: side, y: y, width: width, height: height)
            y += height + 14
        } else {
            groupChips.frame = CGRect(
                x: side, y: y, width: width, height: groupChips.contentHeight
            )
            y += groupChips.contentHeight + 14
        }

        sortLabel.frame = CGRect(x: side, y: y, width: width, height: labelHeight)
        y += labelHeight + 6
        sortRow.frame = CGRect(x: side, y: y, width: width, height: sortRow.contentHeight)
        y += sortRow.contentHeight + 14

        filterLabel.frame = CGRect(x: side, y: y, width: width, height: labelHeight)
        y += labelHeight + 6
        filterRow.frame = CGRect(x: side, y: y, width: width, height: filterRow.contentHeight)
        y += filterRow.contentHeight + 16

        // Clear of the home indicator, which the Apply button's row used to pay for.
        y += 8 + safeAreaInsets.bottom

        let panelHeight = min(bounds.height * 0.8, y)
        panel.frame = CGRect(
            x: 0, y: bounds.height - panelHeight, width: bounds.width, height: panelHeight
        )
        handle.frame = CGRect(x: (bounds.width - 36) / 2, y: 8, width: 36, height: 5)
        title.frame = CGRect(x: side, y: 18, width: 160, height: 20)
        closeButton.frame = CGRect(x: bounds.width - side - 26, y: 16, width: 26, height: 26)
        resetButton.frame = CGRect(x: closeButton.frame.minX - 8 - 54, y: 16, width: 54, height: 26)
    }

    // MARK: - Test seams

    func simulateChipTapForTesting(section: Section, title: String) {
        switch section {
        case .group:  groupChips.simulateTapForTesting(title: title)
        case .sort:   sortRow.simulateTapForTesting(title: title)
        case .filter: filterRow.simulateTapForTesting(title: title)
        }
    }

    func simulateResetForTesting() { handleReset() }

    /// Closes through the same handler the close button and the backdrop use, so the controller
    /// really drops its reference and a second sheet can be presented.
    var emptyGroupTextForTesting: String? { emptyGroupLabel.isHidden ? nil : emptyGroupLabel.text }
    var titleTextForTesting: String? { title.text }
    var isGroupChipRowVisibleForTesting: Bool { !groupChips.isHidden }

    func simulateCloseForTesting() { handleClose() }

    /// The chips actually rendered in the group row, "All" included — read off the buttons rather
    /// than off the arrays they came from, so a sheet handed the right values and building the
    /// wrong chips still fails.
    var groupChipTitlesForTesting: [String] { groupChips.titlesForTesting }

    enum Section { case group, sort, filter }
}

extension TrafficStatusFilter {
    var title: String {
        switch self {
        case .all:     return "All"
        case .success: return "Success"
        case .errors:  return "Errors"
        }
    }
}

/// A wrapping row of selectable chips.
final class ChipRow: UIView {

    struct Item {
        /// `nil` is the "All" chip — the absence of a filter, not a filter matching everything.
        let id: String?
        let title: String
        /// Colour this chip uses when selected. `nil` means the row's default (`theme.accent`) —
        /// only the status row's error chip overrides it, to `theme.danger`.
        let activeColor: OverlayColor?

        init(id: String?, title: String, activeColor: OverlayColor? = nil) {
            self.id = id
            self.title = title
            self.activeColor = activeColor
        }
    }

    private var buttons: [(item: Item, button: UIButton)] = []
    private var onSelect: ((String?) -> Void)?
    private(set) var contentHeight: CGFloat = 30

    func configure(
        items: [Item], selectedId: String?, theme: OverlayTheme, onSelect: @escaping (String?) -> Void
    ) {
        self.onSelect = onSelect
        buttons.forEach { $0.button.removeFromSuperview() }
        buttons = items.map { item in
            let button = UIButton(type: .custom)
            button.setTitle(item.title, for: .normal)
            button.titleLabel?.font = .overlay(ofSize: 12, weight: .medium)
            button.layer.cornerRadius = OverlayTheme.Radius.medium
            button.layer.borderWidth = 1
            button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)

            // `.sf-chip.active` / `.sf-sort-btn.active` / `.sf-status-btn.active` — a tinted
            // outline (active colour text + border, active colour at 12% background), not a solid
            // fill (ios-dp-005).
            let isSelected = item.id == selectedId
            let activeColor = item.activeColor ?? theme.accent
            button.setTitleColor(
                isSelected ? activeColor.uiColor : theme.muted.uiColor, for: .normal
            )
            button.backgroundColor = isSelected
                ? activeColor.withAlpha(0.12).uiColor
                : theme.surface.uiColor
            button.layer.borderColor = isSelected
                ? activeColor.uiColor.cgColor
                : theme.border.uiColor.cgColor

            button.addTarget(self, action: #selector(handleTap(_:)), for: .touchUpInside)
            addSubview(button)
            return (item, button)
        }
        setNeedsLayout()
    }

    @objc private func handleTap(_ sender: UIButton) {
        guard let entry = buttons.first(where: { $0.button === sender }) else { return }
        onSelect?(entry.item.id)
    }

    /// Wraps onto as many lines as the chips need — endpoint chips are host paths and there can
    /// be more of them than fit across a phone.
    func layoutRows(width: CGFloat) {
        let gap: CGFloat = 6
        let height: CGFloat = 30
        var x: CGFloat = 0
        var y: CGFloat = 0

        for (_, button) in buttons {
            var chipWidth = (button.titleLabel?.intrinsicContentSize.width ?? 40) + 20
            chipWidth = min(chipWidth, width)
            if x + chipWidth > width, x > 0 {
                x = 0
                y += height + gap
            }
            button.frame = CGRect(x: x, y: y, width: chipWidth, height: height)
            x += chipWidth + gap
        }
        contentHeight = y + height
    }

    func simulateTapForTesting(title: String) {
        guard let entry = buttons.first(where: { $0.item.title == title }) else { return }
        onSelect?(entry.item.id)
    }

    var titlesForTesting: [String] { buttons.compactMap { $0.button.title(for: .normal) } }
}


#endif

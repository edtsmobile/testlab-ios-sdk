#if canImport(UIKit)
import UIKit

/// A group header in the grouped inspector (FR-039b): the action's label, when it happened, how
/// many records it produced, and a success/error summary — plus the chevron that shows and hides
/// the group's rows (ios-038).
///
/// `design/mobile-sdk-qa.html` has no grouped view, so this is built from the design's existing
/// vocabulary — a card, a pill for the type, and the same success/danger tokens the summary strip
/// and status badges use — rather than invented from nothing. See the 2026-08-10 Decision.
final class ActionGroupHeaderView: UITableViewHeaderFooterView {

    static let reuseId = "ActionGroupHeaderView"
    static let height: CGFloat = 62

    private let card = UIView()
    private let chevron = UIImageView()
    private let typePill = PillLabel()
    private let label = UILabel()
    private let subtitle = UILabel()
    private let countBadge = PillLabel()

    /// Set per `configure`, because a header-footer view is reused across sections and a closure
    /// captured at `init` would toggle whichever group the view was built for.
    private var onToggle: (() -> Void)?

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)

        card.layer.cornerRadius = OverlayTheme.Radius.medium
        card.layer.borderWidth = 1
        contentView.addSubview(card)

        chevron.contentMode = .center
        label.font = .overlay(ofSize: 13, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        subtitle.font = .overlay(ofSize: 10)

        [chevron, typePill, label, subtitle, countBadge].forEach(card.addSubview)

        // The whole card, not a 14 pt chevron: the header is the target a tester aims at, and the
        // glyph alone is well under the 44 pt UIKit asks for.
        card.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handleToggleTap))
        )
        card.isUserInteractionEnabled = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func configure(
        with group: ActionGroup,
        onLogsTab: Bool,
        theme: OverlayTheme,
        isExpanded: Bool,
        onToggle: @escaping () -> Void
    ) {
        card.backgroundColor = theme.surfaceRaised.uiColor
        card.layer.borderColor = theme.border.uiColor.cgColor
        label.textColor = theme.foreground.uiColor
        subtitle.textColor = theme.muted.uiColor

        label.text = group.label

        // An empty group has nothing to reveal, so it gets no chevron and does not toggle —
        // a control that stays visible and silently does nothing is FR-050b's shape. FR-039d's
        // empty group still appears; it is the *collapse affordance* that is withheld, not the
        // group.
        let isCollapsible = !group.isEmpty(onLogsTab: onLogsTab)
        self.onToggle = isCollapsible ? onToggle : nil
        chevron.isHidden = !isCollapsible
        chevron.image = (isExpanded ? OverlayGlyph.chevronDown : .chevronRight)
            .image(size: CGSize(width: 14, height: 14))
        chevron.tintColor = theme.muted.uiColor
        card.accessibilityLabel = isCollapsible
            ? (isExpanded ? "Collapse group" : "Expand group")
            : nil

        switch group.key {
        case .action(let action):
            typePill.setText(Self.shortType(action.type))
            typePill.apply(foreground: theme.accent, background: theme.accent.withAlpha(0.12))
        case .unattributed:
            // Unattributed is not an interaction; a type pill would imply one.
            typePill.setText("-")
            typePill.apply(foreground: theme.muted, background: theme.surfaceHighest)
        case .baseURL:
            // Named rather than blank: the same card shape carries both axes (ios-041), and a
            // header with no pill at all would read as a rendering gap next to one that has it.
            typePill.setText("HOST")
            typePill.apply(foreground: theme.muted, background: theme.surfaceHighest)
        }

        var parts: [String] = []
        if let occurredAt = group.occurredAt {
            parts.append(TrafficRowCell.time.string(from: occurredAt))
        }
        // Where the interaction happened. Two taps on the same control name in different screens
        // are otherwise indistinguishable in a list of headers, and the field is already on the
        // entity — Android's group card carries it as a pill for the same reason.
        if let action = group.action, !action.screenContext.isEmpty {
            parts.append(action.screenContext)
        }
        if let action = group.action, action.labelSource == .positional {
            // Honest about label quality rather than presenting a positional fallback as though
            // it were read off the control — the SwiftUI asymmetry measured at ios-006.
            parts.append("positional label")
        }
        if !onLogsTab {
            if group.successCount > 0 { parts.append("\(group.successCount) ok") }
            if group.errorCount > 0 { parts.append("\(group.errorCount) failed") }
        } else if group.errorLogCount > 0 {
            parts.append("\(group.errorLogCount) error")
        }
        subtitle.text = parts.joined(separator: " · ")

        let count = group.recordCount(onLogsTab: onLogsTab)
        countBadge.setText("\(count)")
        // An empty group is the point of FR-039d, so it is marked rather than left looking like a
        // rendering glitch.
        let hasErrors = onLogsTab ? group.errorLogCount > 0 : group.errorCount > 0
        let colour: OverlayColor = count == 0
            ? theme.muted
            : (hasErrors ? theme.danger : theme.success)
        countBadge.apply(foreground: colour, background: colour.withAlpha(0.12))

        setNeedsLayout()
    }

    @objc private func handleToggleTap() {
        onToggle?()
    }

    /// A tap on a header cannot be delivered in a test bundle with no app host (the 2026-08-07
    /// Decision on `sendActions`), so tests drive the recognizer's own action.
    func simulateToggleTapForTesting() {
        handleToggleTap()
    }

    var chevronIsVisibleForTesting: Bool { !chevron.isHidden }
    var subtitleForTesting: String? { subtitle.text }
    var accessibilityLabelForTesting: String? { card.accessibilityLabel }

    private static func shortType(_ type: UserAction.ActionType) -> String {
        switch type {
        case .tap:        return "TAP"
        case .longPress:  return "HOLD"
        case .swipe:      return "SWIPE"
        case .scroll:     return "SCROLL"
        case .textInput:  return "TYPE"
        case .appLaunch:  return "LAUNCH"
        case .foreground: return "FG"
        case .background: return "BG"
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 16
        // The top inset is the only separation between one group and the previous group's last
        // row, since sections carry no footer.
        card.frame = contentView.bounds.inset(
            by: UIEdgeInsets(top: 12, left: side, bottom: 4, right: side)
        )

        let inset: CGFloat = 10
        // The chevron keeps its column whether or not it is drawn: a group that loses its
        // chevron under a filter would otherwise shift its whole header sideways while the
        // tester is reading it.
        chevron.frame = CGRect(x: inset, y: 11, width: 14, height: 14)
        let pillX = chevron.frame.maxX + 6
        typePill.frame = CGRect(x: pillX, y: 9, width: typePill.preferredWidth, height: 18)
        countBadge.frame = CGRect(
            x: card.bounds.width - inset - countBadge.preferredWidth, y: 9,
            width: countBadge.preferredWidth, height: 18
        )
        let labelX = typePill.frame.maxX + 8
        label.frame = CGRect(
            x: labelX, y: 7, width: max(0, countBadge.frame.minX - 8 - labelX), height: 18
        )
        subtitle.frame = CGRect(
            x: pillX, y: 28, width: max(0, card.bounds.width - inset - pillX), height: 13
        )
    }
}

#endif

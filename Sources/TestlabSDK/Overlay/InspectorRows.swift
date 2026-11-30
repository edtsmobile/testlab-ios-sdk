#if canImport(UIKit)
import UIKit

/// One request in the traffic tab — the design's `mock-row`: a method pill, the path, and a
/// status badge with timing and size underneath.
final class TrafficRowCell: UITableViewCell {

    static let reuseId = "TrafficRowCell"

    private let card = UIView()
    private let methodPill = PillLabel()
    private let path = UILabel()
    private let subtitle = UILabel()
    private let statusBadge = PillLabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        card.layer.cornerRadius = OverlayTheme.Radius.large
        card.layer.borderWidth = 1
        contentView.addSubview(card)

        path.font = .overlay(ofSize: 13, weight: .medium)
        path.lineBreakMode = .byTruncatingMiddle
        subtitle.font = .overlay(ofSize: 11)

        [methodPill, path, subtitle, statusBadge].forEach(card.addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    /// - Parameter showingHost: `false` when the group header already names it (ios-041).
    func configure(with request: TrafficRequest, theme: OverlayTheme, showingHost: Bool = true) {
        card.backgroundColor = theme.surface.uiColor
        card.layer.borderColor = theme.border.uiColor.cgColor
        path.textColor = theme.foreground.uiColor
        subtitle.textColor = theme.muted.uiColor

        let pill = TrafficRowCell.methodPill(for: request.method, theme: theme)
        methodPill.setText(request.method.uppercased())
        methodPill.apply(foreground: pill.foreground, background: pill.background, border: pill.border)

        path.text = showingHost ? request.displayURL : request.displayPath
        subtitle.text = TrafficRowCell.subtitle(for: request)

        switch request.outcome {
        case .inProgress:
            // Named, not blank. FR-025's in-progress state is information — an empty badge reads
            // as a request that produced nothing.
            statusBadge.setText("···")
            statusBadge.apply(foreground: theme.muted, background: theme.surfaceRaised)
        case .success(let code):
            statusBadge.setText("\(code)")
            let colour = TrafficRowCell.statusColor(for: code, theme: theme)
            statusBadge.apply(foreground: colour, background: colour.withAlpha(0.12))
        case .failure(let code, _):
            statusBadge.setText(code.map(String.init) ?? "ERR")
            let colour = code.map { TrafficRowCell.statusColor(for: $0, theme: theme) } ?? theme.danger
            statusBadge.apply(foreground: colour, background: colour.withAlpha(0.12))
        }
        setNeedsLayout()
    }

    /// `.status-2xx/3xx/4xx/5xx` — four hues by the numeric code, independent of the model's
    /// binary success/failure `Outcome` split (`InspectorModel.swift`'s `errorStatusFloor`), which
    /// exists for filtering, not for colour (ios-dp-003).
    private static func statusColor(for code: Int, theme: OverlayTheme) -> OverlayColor {
        switch code {
        case 100..<200: return theme.muted
        case 200..<300: return theme.accent
        case 300..<400: return theme.info
        case 400..<500: return theme.warn
        default:        return theme.danger
        }
    }

    /// The design's five literal `--method-*` pairs (`OverlayTheme.MethodPill`), not the semantic
    /// tokens — ios-dp-014.
    private static func methodPill(for method: String, theme: OverlayTheme) -> OverlayTheme.MethodPill {
        switch method.uppercased() {
        case "GET":    return theme.methodGet
        case "POST":   return theme.methodPost
        case "PUT":    return theme.methodPut
        case "DELETE": return theme.methodDelete
        case "PATCH":  return theme.methodPatch
        default:
            return OverlayTheme.MethodPill(
                foreground: theme.muted, background: theme.muted.withAlpha(0.12), border: theme.border
            )
        }
    }

    private static func subtitle(for request: TrafficRequest) -> String {
        var parts: [String] = [Self.time.string(from: request.startedAt)]
        if let duration = request.durationMs { parts.append("\(duration) ms") }
        if let size = request.responseSizeBytes { parts.append(byteCount(size)) }
        if case .failure(_, let error) = request.outcome, let error = error, !error.isEmpty {
            parts.append(error)
        }
        return parts.joined(separator: " · ")
    }

    /// One implementation, shared with the detail screen and the shared report (ios-085).
    private static func byteCount(_ bytes: Int) -> String { TransactionShareReport.byteCount(bytes) }

    static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var pathTextForTesting: String? { path.text }


    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 16
        card.frame = contentView.bounds.inset(
            by: UIEdgeInsets(top: 3, left: side, bottom: 3, right: side)
        )

        let inset: CGFloat = 12
        methodPill.frame = CGRect(x: inset, y: 12, width: methodPill.preferredWidth, height: 18)
        statusBadge.frame = CGRect(
            x: card.bounds.width - inset - statusBadge.preferredWidth, y: 12,
            width: statusBadge.preferredWidth, height: 18
        )
        let pathX = methodPill.frame.maxX + 8
        path.frame = CGRect(
            x: pathX, y: 11,
            width: max(0, statusBadge.frame.minX - 8 - pathX), height: 18
        )
        subtitle.frame = CGRect(
            x: inset, y: 34, width: card.bounds.width - inset * 2, height: 14
        )
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: 62)
    }
}

/// One line in the app-log tab: a level chip, the message, and tag/time/source underneath.
final class LogRowCell: UITableViewCell {

    static let reuseId = "LogRowCell"

    private let card = UIView()
    private let levelChip = PillLabel()
    private let message = UILabel()
    private let subtitle = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        card.layer.cornerRadius = OverlayTheme.Radius.large
        card.layer.borderWidth = 1
        contentView.addSubview(card)

        // Two lines in the list; the untruncated message is FR-037a's detail view (ios-010).
        message.font = .overlay(ofSize: 13, weight: .medium)
        message.numberOfLines = 2
        subtitle.font = .overlay(ofSize: 11)

        [levelChip, message, subtitle].forEach(card.addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    var messageTextForTesting: String? { message.text }

    func configure(with event: AppLogEvent, theme: OverlayTheme) {
        card.backgroundColor = theme.surface.uiColor
        card.layer.borderColor = theme.border.uiColor.cgColor
        message.textColor = theme.foreground.uiColor
        subtitle.textColor = theme.muted.uiColor

        let colour = LogRowCell.levelColor(for: event.level, theme: theme)
        levelChip.setText(LogRowCell.levelInitial(for: event.level))
        levelChip.apply(foreground: colour, background: colour.withAlpha(0.12))

        message.text = event.message
        // `source` is shown because R12 makes platform logs best-effort and facade logs
        // guaranteed. A tester chasing a missing line needs to know which kind they are looking
        // at, or the documented boundary is invisible.
        subtitle.text = [
            event.tag,
            TrafficRowCell.time.string(from: event.loggedAt),
            event.source.rawValue
        ].joined(separator: " · ")
        setNeedsLayout()
    }

    /// Shared with the detail view's header badge — an `error` that is red in the list and blue
    /// on its own detail screen reads as two different records.
    static func levelColor(
        for level: AppLogEvent.Level, theme: OverlayTheme
    ) -> OverlayColor {
        switch level {
        case .verbose: return theme.muted
        // `.log-level-d { color: var(--info) }`, `.log-level-i { color: var(--accent) }` — iOS
        // had these two swapped (ios-dp-002).
        case .debug:   return theme.info
        case .info:    return theme.accent
        case .warn:    return theme.warn
        case .error:   return theme.danger
        }
    }

    /// The design's single-letter level icons (`log-icon-d/i/w/e`). `verbose` has no icon there;
    /// `V` keeps the column aligned rather than leaving a hole.
    private static func levelInitial(for level: AppLogEvent.Level) -> String {
        String(level.rawValue.prefix(1)).uppercased()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 16
        card.frame = contentView.bounds.inset(
            by: UIEdgeInsets(top: 3, left: side, bottom: 3, right: side)
        )

        let inset: CGFloat = 12
        levelChip.frame = CGRect(x: inset, y: 12, width: 20, height: 18)
        let textX = levelChip.frame.maxX + 8
        let textWidth = max(0, card.bounds.width - textX - inset)
        message.frame = CGRect(x: textX, y: 10, width: textWidth, height: 34)
        subtitle.frame = CGRect(x: textX, y: 46, width: textWidth, height: 14)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: 72)
    }
}

/// A small rounded label — method pills, status badges, level chips.
final class PillLabel: UIView {

    private let label = UILabel()

    init() {
        super.init(frame: .zero)
        label.font = UIFont.overlayMono(ofSize: 10, weight: .bold)
        label.textAlignment = .center
        layer.cornerRadius = OverlayTheme.Radius.small
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func setText(_ text: String) {
        label.text = text
        setNeedsLayout()
    }

    var text: String? { label.text }

    func apply(foreground: OverlayColor, background: OverlayColor, border: OverlayColor? = nil) {
        label.textColor = foreground.uiColor
        backgroundColor = background.uiColor
        if let border = border {
            layer.borderWidth = 1
            layer.borderColor = border.uiColor.cgColor
        } else {
            layer.borderWidth = 0
        }
    }

    var preferredWidth: CGFloat {
        max(28, (label.text?.size(withAttributes: [.font: label.font as Any]).width ?? 0) + 14)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
    }
}

#endif

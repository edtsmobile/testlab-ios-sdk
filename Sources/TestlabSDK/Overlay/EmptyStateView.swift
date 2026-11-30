#if canImport(UIKit)
import UIKit

/// What a screen shows when it has nothing to list (ios-051).
///
/// Before this, five screens each built their own `UILabel` — same `systemFont(ofSize: 12)`,
/// same centring, five copies of it — and every one of them was a paragraph of small grey text.
/// Android has **two** deliberate shapes instead, and this is both of them:
///
/// - **`.message`** — one centred line, for the tabs that list records (Network, Logs, and the
///   crash report's two tabs). Android's `EmptyStateMessage`, `NetworkEmptyState`,
///   `ConsoleEmptyState` and `TimelineEmptyState` are all this, at 14 sp mono.
/// - **`.illustrated`** — a glyph, a bold title and a muted line under it, for the library-shaped
///   screens (Capture Library, Crash History). Android's `CaptureLibraryTab` and
///   `CrashHistoryTab` each draw a 40 dp icon, a semibold title and a smaller detail line.
///
/// Which shape a screen takes is not decoration. A list tab is empty *often* — a filter narrowed
/// it a second ago — and a large illustration every time a tester types in the search box would
/// be noise. A library screen is empty **once**, before the tester has ever taken a capture, and
/// that is exactly when they need telling how to make one.
///
/// IBM Plex Mono, as Android's are (`IbmPlexMonoFamily`). It was the system monospace until
/// ios-dp-015 bundled the face.
final class EmptyStateView: UIView {

    enum Style {
        /// One centred line.
        case message(String)
        /// A glyph, a title, and a line of detail under it.
        case illustrated(glyph: OverlayGlyph, title: String, detail: String)
    }

    private static let glyphSize = CGSize(width: 32, height: 32)
    private static let titleGap: CGFloat = 8
    private static let detailGap: CGFloat = 4

    private let glyphView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()

    private var style: Style
    private var theme: OverlayTheme

    init(style: Style, theme: OverlayTheme) {
        self.style = style
        self.theme = theme
        super.init(frame: .zero)
        isUserInteractionEnabled = false

        glyphView.contentMode = .scaleAspectFit
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0
        [glyphView, titleLabel, detailLabel].forEach(addSubview)

        apply(style: style)
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    /// Re-styled in place rather than rebuilt: the inspector swaps between "nothing matches" and
    /// "nothing captured" on every refresh tick, and replacing the view each time would fight the
    /// layout it sits in.
    func apply(style: Style) {
        self.style = style
        switch style {
        case .message(let message):
            glyphView.isHidden = true
            titleLabel.isHidden = true
            detailLabel.isHidden = false
            detailLabel.text = message
            detailLabel.font = UIFont.overlayMono(ofSize: 13, weight: .regular)

        case .illustrated(let glyph, let title, let detail):
            glyphView.isHidden = false
            glyphView.image = glyph.image(size: Self.glyphSize)
            titleLabel.isHidden = false
            titleLabel.text = title
            titleLabel.font = UIFont.overlayMono(ofSize: 13, weight: .semibold)
            detailLabel.isHidden = false
            detailLabel.text = detail
            detailLabel.font = UIFont.overlayMono(ofSize: 11, weight: .regular)
        }
        apply(theme: theme)
        setNeedsLayout()
    }

    /// The illustrated glyph's image, or `nil` for a one-line message.
    var glyphImageForTesting: UIImage? { glyphView.isHidden ? nil : glyphView.image }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        glyphView.tintColor = theme.muted.uiColor
        // The title is foreground and the detail muted, so the one-line answer reads first and
        // the explanation second — Android's `onSurface` / `onSurfaceVariant` pair.
        titleLabel.textColor = theme.foreground.uiColor
        detailLabel.textColor = theme.muted.uiColor
    }

    /// The content's height at a width, so a caller that stacks rather than centres can ask.
    func height(forWidth width: CGFloat) -> CGFloat {
        let textWidth = max(0, width - 32)
        var height: CGFloat = 0
        if !glyphView.isHidden { height += Self.glyphSize.height + Self.titleGap }
        if !titleLabel.isHidden { height += ceil(labelHeight(titleLabel, width: textWidth)) + Self.detailGap }
        height += ceil(labelHeight(detailLabel, width: textWidth))
        return height
    }

    private func labelHeight(_ label: UILabel, width: CGFloat) -> CGFloat {
        label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let textWidth = max(0, bounds.width - 32)
        let content = height(forWidth: bounds.width)
        // Centred in whatever box the caller gave, not pinned to the top: an empty tab's message
        // sitting under the toolbar reads as a row that failed to render.
        var y = max(0, (bounds.height - content) / 2)

        if !glyphView.isHidden {
            glyphView.frame = CGRect(
                x: (bounds.width - Self.glyphSize.width) / 2, y: y,
                width: Self.glyphSize.width, height: Self.glyphSize.height
            )
            y += Self.glyphSize.height + Self.titleGap
        }
        if !titleLabel.isHidden {
            let height = ceil(labelHeight(titleLabel, width: textWidth))
            titleLabel.frame = CGRect(x: 16, y: y, width: textWidth, height: height)
            y += height + Self.detailGap
        }
        detailLabel.frame = CGRect(
            x: 16, y: y, width: textWidth, height: ceil(labelHeight(detailLabel, width: textWidth))
        )
    }

    // MARK: - Test seams

    /// Everything the screen says, in reading order — what the old single-label seams returned,
    /// so a test asserting the message still asserts the message.
    var messageForTesting: String {
        [titleLabel.isHidden ? nil : titleLabel.text, detailLabel.text]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    var hasGlyphForTesting: Bool { !glyphView.isHidden && glyphView.image != nil }
    var titleForTesting: String? { titleLabel.isHidden ? nil : titleLabel.text }
    var detailForTesting: String? { detailLabel.text }
}

#endif

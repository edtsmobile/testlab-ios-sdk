#if canImport(UIKit)
import UIKit

/// One titled, separately-copyable section of the detail view — the design's `detail-section`.
///
/// FR-027c requires "copy any section", so the copy button belongs here rather than once at the
/// top: a tester wants the response body *or* the headers, not the whole screen pasted into a
/// ticket.
/// Not `final`: `DetailActionsView` below is a section whose card is a pair of buttons.
class DetailSectionView: UIView {

    /// The drawn body, when the section is an image (ios-045).
    private(set) var imageView: UIImageView?
    /// The thumbnails of the images a text body links to (ios-171), or `nil`.
    private(set) var imageStrip: ResponseImageStrip?
    /// Opens the drawn body in the preview sheet (ios-171), when the section was given one.
    private var openImage: (() -> Void)?

    private let titleLabel = UILabel()
    private let copyButton = UIButton(type: .custom)
    private let card = UIView()
    private let textView = UITextView()
    private let rowsStack = UIStackView()
    /// The headers table (ios-046), or `nil` for every other section shape.
    private var headerTable: HeaderTableView?
    private let footnote = UILabel()

    private(set) var sectionTitle: String?
    /// The searchable payload, or `nil` for a key/value section.
    private(set) var rawText: String?
    private(set) var isSearchable = false

    /// Syntax spans for a JSON body (ios-050), empty for anything else. Held so the search
    /// highlight can be layered *over* the colouring instead of replacing it.
    private var jsonTokens: [JSONSyntax.Token] = []

    private var theme: OverlayTheme
    private let onCopy: (String) -> Void
    private var copyPayload: String = ""

    /// A key/value section — the General block, or a log's metadata.
    init(
        title: String, rows: [(String, String)], theme: OverlayTheme,
        onCopy: @escaping (String) -> Void
    ) {
        self.theme = theme
        self.onCopy = onCopy
        super.init(frame: .zero)
        sectionTitle = title
        buildChrome(title: title)

        rowsStack.axis = .vertical
        rowsStack.spacing = 0
        for (key, value) in rows {
            rowsStack.addArrangedSubview(KeyValueRow(key: key, value: value, theme: theme))
        }
        card.addSubview(rowsStack)
        textView.isHidden = true

        copyPayload = rows.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
        apply(theme: theme)
    }

    /// A monospaced payload — headers, a body, or the cURL command.
    init(
        title: String, monospacedText: String, searchable: Bool, theme: OverlayTheme,
        onCopy: @escaping (String) -> Void
    ) {
        self.theme = theme
        self.onCopy = onCopy
        super.init(frame: .zero)
        sectionTitle = title
        rawText = monospacedText
        isSearchable = searchable
        buildChrome(title: title)

        textView.isEditable = false
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        textView.font = UIFont.overlayMono(ofSize: 11, weight: .regular)
        textView.text = monospacedText
        card.addSubview(textView)
        // Tokenised once here, not on every keystroke: search repaints this section on each
        // character typed, and re-scanning an 8 KB body per keystroke is work the main thread does
        // not need to repeat for a string that cannot change (FR-029).
        // Coloured up to a size, not past it (ios-147): bodies are now whole up to 1 MB, and
        // tokenising and attributing a megabyte on the main thread would stall the overlay. Past
        // the limit it is still beautified and monospaced, only not coloured.
        jsonTokens = monospacedText.utf16.count <= DetailSectionView.colourLimit
            && JSONBeautifier.looksLikeJSON(monospacedText)
            ? JSONSyntax.tokens(in: monospacedText)
            : []
        rowsStack.isHidden = true

        copyPayload = monospacedText
        apply(theme: theme)
    }

    /// The request/response **headers**, as a `KEY | VALUE` table (ios-046).
    ///
    /// A third shape rather than the key/value one above, because that one is built for the
    /// General block's short, known values: it truncates the value in the middle and pins every
    /// row to 30 pt. Headers are the opposite — a `User-Agent`, a `Content-Security-Policy` or a
    /// redacted `Authorization` is long, and *which* long string it is, is the reason the tester
    /// opened the tab. Truncating them would take information away that the monospaced block this
    /// replaces was showing in full.
    ///
    /// The copy payload is byte-identical to what the block produced — `key: value` per line,
    /// sorted — so the table changes what is on screen and nothing about what lands in a ticket.
    init(
        title: String, headerRows: [(String, String)], theme: OverlayTheme,
        onCopy: @escaping (String) -> Void
    ) {
        self.theme = theme
        self.onCopy = onCopy
        super.init(frame: .zero)
        sectionTitle = title
        buildChrome(title: title)

        let table = HeaderTableView(pairs: headerRows, theme: theme)
        card.addSubview(table)
        headerTable = table
        textView.isHidden = true
        rowsStack.isHidden = true

        copyPayload = headerRows.isEmpty
            ? HeaderTableView.emptyPlaceholder
            : headerRows.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
        // **The searched text is the copied text** (ios-047). One string serves the copy button,
        // the search and the highlight, so a match can never be found at an offset the table
        // cannot point at. `DetailTextSearch` then works here unchanged — the table only has to
        // map a range in that string back onto the cell it came from.
        if !headerRows.isEmpty {
            rawText = copyPayload
            isSearchable = true
        }
        apply(theme: theme)
    }

    /// An image body, drawn rather than described (ios-045).
    ///
    /// The tester was reading `<8090 bytes, not UTF-8>`, which is true and useless. The bytes were
    /// already captured and are now kept on disk (`BinaryBodyStore`), so this draws them.
    ///
    /// **Not searchable, and the copy payload stays the text.** A picture has nothing to search,
    /// and a tester copying this section into a ticket wants the fact — the size and the type —
    /// not an image they cannot paste as text.
    /// - Parameter onShare: when given (ios-145), the header button **shares the picture** rather
    ///   than copying the caption: a tester who wants an image body wants the image, in a chat or
    ///   a ticket, and the caption only says how many bytes it was.
    /// - Parameter onOpen: when given (ios-171), a tap on the picture opens it in the preview
    ///   sheet, as Android's response image card does.
    init(title: String, imageBody: UIImage, caption: String, theme: OverlayTheme,
         onCopy: @escaping (String) -> Void, onShare: ((UIImage) -> Void)? = nil,
         onOpen: (() -> Void)? = nil) {
        self.theme = theme
        self.onCopy = onCopy
        super.init(frame: .zero)
        sectionTitle = title
        buildChrome(title: title)
        if let onShare = onShare {
            shareAction = { onShare(imageBody) }
            copyButton.accessibilityLabel = "Share image"
        }

        let view = UIImageView(image: imageBody)
        view.contentMode = .scaleAspectFit
        // Checkerboard-free: a transparent PNG on a dark card reads as the card, which is honest
        // about what the bytes contain.
        view.clipsToBounds = true
        card.addSubview(view)
        imageView = view
        if let onOpen = onOpen {
            openImage = onOpen
            view.isUserInteractionEnabled = true
            view.addGestureRecognizer(
                UITapGestureRecognizer(target: self, action: #selector(handleImageTap))
            )
            view.accessibilityTraits = [.image, .button]
        }

        textView.isHidden = true
        rowsStack.isHidden = true
        copyPayload = caption
        // Every other initialiser ends here; this one did not (since ios-045), so the title kept
        // UIKit's default colour and the button kept the copy glyph even once it shared (found
        // rendering ios-146).
        apply(theme: theme)
    }

    /// The images a text response body links to, as a sideways strip of thumbnails (ios-171):
    /// Android's `DetectedImagesSection`, above the body it was found in.
    ///
    /// No card around the strip: each thumbnail is its own card, as on Android, and a card of
    /// cards reads as one more box than there is. The header button copies the URLs, one per
    /// line, which is what a ticket wants from forty pictures.
    init(title: String, imageURLs: [String], theme: OverlayTheme,
         onCopy: @escaping (String) -> Void, onSelect: @escaping (String) -> Void) {
        self.theme = theme
        self.onCopy = onCopy
        super.init(frame: .zero)
        sectionTitle = title
        buildChrome(title: title)

        let strip = ResponseImageStrip(urls: imageURLs, theme: theme)
        strip.onSelect = onSelect
        card.addSubview(strip)
        imageStrip = strip

        textView.isHidden = true
        rowsStack.isHidden = true
        copyPayload = imageURLs.joined(separator: "\n")
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    @objc private func handleImageTap() { openImage?() }

    private func buildChrome(title: String) {
        titleLabel.text = title.uppercased()
        titleLabel.font = .overlay(ofSize: 10, weight: .semibold)

        copyButton.setImage(OverlayGlyph.copy.image(size: CGSize(width: 12, height: 12)), for: .normal)
        copyButton.accessibilityLabel = "Copy \(title)"
        copyButton.layer.cornerRadius = OverlayTheme.Radius.small
        copyButton.layer.borderWidth = 1
        copyButton.addTarget(self, action: #selector(handleCopy), for: .touchUpInside)

        card.layer.cornerRadius = OverlayTheme.Radius.large
        card.layer.borderWidth = 1

        footnote.font = .overlay(ofSize: 10)
        footnote.numberOfLines = 0
        footnote.isHidden = true

        addSubview(titleLabel)
        addSubview(copyButton)
        addSubview(card)
        addSubview(footnote)
    }

    /// A note under the card — used to say a cURL command carries masked values or a truncated
    /// body, rather than letting the tester find out by running it.
    func setFootnote(_ text: String) {
        footnote.text = text
        footnote.isHidden = text.isEmpty
        setNeedsLayout()
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        titleLabel.textColor = theme.muted.uiColor
        if !isShowingCopyFeedback {
            copyButton.tintColor = theme.muted.uiColor
            copyButton.setImage(
                headerGlyph.image(size: CGSize(width: 12, height: 12)), for: .normal
            )
        }
        copyButton.backgroundColor = theme.surface.uiColor
        copyButton.layer.borderColor = theme.border.uiColor.cgColor
        card.backgroundColor = imageStrip == nil ? theme.surface.uiColor : .clear
        card.layer.borderColor = theme.border.uiColor.cgColor
        card.layer.borderWidth = imageStrip == nil ? 1 : 0
        imageStrip?.apply(theme: theme)
        textView.textColor = theme.foreground.uiColor
        // Repaint the colouring on a theme change; `textColor` alone cannot reach spans.
        if !jsonTokens.isEmpty, let text = rawText {
            textView.attributedText = syntaxColoured(text, theme: theme)
        }
        footnote.textColor = theme.warn.uiColor
        rowsStack.arrangedSubviews.compactMap { $0 as? KeyValueRow }.forEach { $0.apply(theme: theme) }
        headerTable?.apply(theme: theme)
    }

    /// The longest text JSON colouring is applied to (ios-147).
    static let colourLimit = 150_000
    /// Past this many characters the text is certainly taller than the card's cap, so it is not
    /// measured at all: `sizeThatFits` on a megabyte of text is main-thread work for a known answer.
    static let measureLimit = 40_000
    /// The card's ceiling, past which the text scrolls inside it.
    static let textCap: CGFloat = 360

    /// The measured text height for the last width, so layout and sizing agree without measuring
    /// twice.
    private var measuredText: (width: CGFloat, height: CGFloat)?

    private func textHeight(forWidth width: CGFloat) -> CGFloat {
        if let measured = measuredText, abs(measured.width - width) < 0.5 { return measured.height }
        let height = textView.text.utf16.count > DetailSectionView.measureLimit
            ? .greatestFiniteMagnitude
            : textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        measuredText = (width, height)
        return height
    }

    private var isShowingCopyFeedback = false
    /// Set for a shareable image body (ios-145): the header button shares instead of copying.
    private var shareAction: (() -> Void)?

    private var headerGlyph: OverlayGlyph { shareAction == nil ? .copy : .share }

    /// `.detail-copy-btn.copied` — the icon swaps to a checkmark and turns success-green for
    /// ~1.6s after a tap, so "did that actually copy" isn't left to a guess (ios-dp-006).
    @objc private func handleCopy() {
        // The share sheet is its own feedback; no tick for it.
        if let share = shareAction {
            share()
            return
        }
        onCopy(copyPayload)
        isShowingCopyFeedback = true
        copyButton.tintColor = theme.success.uiColor
        copyButton.setImage(
            OverlayGlyph.tick.image(size: CGSize(width: 12, height: 12)), for: .normal
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            guard let self = self, self.isShowingCopyFeedback else { return }
            self.isShowingCopyFeedback = false
            self.apply(theme: self.theme)
        }
    }

    /// Highlights every match and marks the current one more strongly, so ▲/▼ visibly moves
    /// rather than only changing a counter.
    /// The body as it reads with no search running: monospaced, and syntax-coloured when it is
    /// JSON. **The base every repaint starts from** — a search that rebuilt plain text would strip
    /// the colouring the moment a tester typed a character into the field beside it.
    private func syntaxColoured(_ text: String, theme: OverlayTheme) -> NSMutableAttributedString {
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: UIFont.overlayMono(ofSize: 11, weight: .regular),
            .foregroundColor: theme.foreground.uiColor
        ])
        for token in jsonTokens {
            let range = NSRange(token.range, in: text)
            var attributes: [NSAttributedString.Key: Any] = [
                .foregroundColor: Self.colour(for: token.kind, theme: theme)
            ]
            // Keys and literals carry weight as well as hue — Android does the same, and it is
            // what keeps the structure readable for anyone who cannot separate the two colours.
            if token.kind == .key || token.kind == .literal {
                attributes[.font] = UIFont.overlayMono(ofSize: 11, weight: .semibold)
            }
            attributed.addAttributes(attributes, range: range)
        }
        return attributed
    }

    /// Android's roles, mapped onto this SDK's own palette so both themes stay legible:
    /// accent for keys, success for strings, and the PUT/PATCH pill foregrounds for numbers and
    /// literals — the same two pills Android reaches for.
    static func colour(for kind: JSONSyntax.Kind, theme: OverlayTheme) -> UIColor {
        switch kind {
        case .key:     return theme.accent.uiColor
        case .string:  return theme.success.uiColor
        case .number:  return theme.methodPut.foreground.uiColor
        case .literal: return theme.methodPatch.foreground.uiColor
        }
    }

    func highlight(
        matches: [Range<String.Index>], current: Range<String.Index>?, theme: OverlayTheme
    ) {
        guard isSearchable, let text = rawText else { return }
        if let table = headerTable {
            table.highlight(matches: matches, current: current, in: text, theme: theme)
            return
        }
        let attributed = syntaxColoured(text, theme: theme)
        for match in matches {
            let nsRange = NSRange(match, in: text)
            let isCurrent = match == current
            attributed.addAttributes([
                .backgroundColor: isCurrent
                    ? theme.accent.uiColor
                    : theme.accent.withAlpha(0.25).uiColor,
                // Only the *current* match overrides the token colour, because it sits on a solid
                // accent fill that a green or amber would disappear into. A non-current match keeps
                // its syntax colour under a translucent wash — colouring it plain would make the
                // body flicker between schemes as ▼ steps through.
                .foregroundColor: isCurrent
                    ? theme.textOnAccent.uiColor
                    : attributed.attribute(.foregroundColor, at: nsRange.location, effectiveRange: nil)
                        ?? theme.foreground.uiColor
            ], range: nsRange)
        }
        textView.attributedText = attributed
        if let current = current {
            // Bring the current match on screen; a counter that moves while the text does not is
            // worse than no navigation.
            textView.scrollRangeToVisible(NSRange(current, in: text))
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let cardHeight: CGFloat
        if imageStrip != nil {
            cardHeight = ResponseImageStrip.height
        } else if let table = headerTable {
            // Same 360 pt ceiling the monospaced sections take, for the same reason: twenty
            // response headers must not push the body section off the end of the scroll view.
            // Past the cap the table scrolls inside its own card.
            cardHeight = min(table.contentHeight(forWidth: width), 360)
        } else if let image = imageView?.image, image.size.width > 0 {
            // The picture at the card's width, by its own aspect ratio, inside the 12 pt inset,
            // under the same 360 pt ceiling as every other body. It used to fall through to the
            // text branch below, which measured the hidden, empty text view: one line tall, so a
            // 35 KB JPEG was drawn about 12 pt high (ios-045's device run).
            let fitted = (width - 24) * image.size.height / image.size.width
            cardHeight = min(fitted + 24, 360)
        } else if rowsStack.isHidden {
            // Capped so one enormous body cannot make the scroll view unusable; the section
            // scrolls internally past the cap.
            cardHeight = min(textHeight(forWidth: width), DetailSectionView.textCap)
        } else {
            cardHeight = CGFloat(rowsStack.arrangedSubviews.count) * KeyValueRow.height
        }
        let footnoteHeight: CGFloat = footnote.isHidden ? 0 : 30
        return 18 + cardHeight + footnoteHeight
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        titleLabel.frame = CGRect(x: 2, y: 0, width: bounds.width - 30, height: 14)
        copyButton.frame = CGRect(x: bounds.width - 26, y: -2, width: 26, height: 20)

        let footnoteHeight: CGFloat = footnote.isHidden ? 0 : 30
        card.frame = CGRect(
            x: 0, y: 18, width: bounds.width, height: max(0, bounds.height - 18 - footnoteHeight)
        )
        textView.frame = card.bounds
        // **Measured, not read from `contentSize`** (ios-147). With scrolling off, a text view's
        // `contentSize` is its own frame, so the old comparison was never true and a long body,
        // a long response or a long cURL could not be scrolled at all.
        textView.isScrollEnabled = textHeight(forWidth: card.bounds.width) > card.bounds.height + 0.5
        rowsStack.frame = card.bounds
        headerTable?.frame = card.bounds
        // Inset inside the card so the picture reads as content on a surface rather than as the
        // surface itself — the same 12 pt the header table's rows use.
        imageView?.frame = card.bounds.insetBy(dx: 12, dy: 12)
        imageStrip?.frame = card.bounds
        footnote.frame = CGRect(
            x: 2, y: card.frame.maxY + 4, width: bounds.width - 4, height: max(0, footnoteHeight - 4)
        )
    }

    // MARK: - Test seams

    func simulateCopyForTesting() { handleCopy() }
    func simulateImageTapForTesting() { handleImageTap() }
    var opensImageForTesting: Bool { openImage != nil }
    var headerButtonLabelForTesting: String? { copyButton.accessibilityLabel }
    var isTextScrollableForTesting: Bool { textView.isScrollEnabled }
    var shownTextForTesting: String? { textView.text }
    var isColouredForTesting: Bool { !jsonTokens.isEmpty }
    var headerButtonImageForTesting: UIImage? { copyButton.image(for: .normal) }
    var titleColorForTesting: UIColor? { titleLabel.textColor }
    var footnoteTextForTesting: String? { footnote.isHidden ? nil : footnote.text }
    var copyPayloadForTesting: String { copyPayload }

    /// What the body is actually drawing, so a test can assert the colouring and that a search
    /// does not wipe it (ios-050).
    var bodyAttributedTextForTesting: NSAttributedString? { textView.attributedText }
    var jsonTokenCountForTesting: Int { jsonTokens.count }
    var displayedTextForTesting: String? {
        if headerTable != nil { return copyPayload }
        return rowsStack.isHidden ? textView.text : copyPayload
    }
    var headerTableForTesting: HeaderTableView? { headerTable }

    /// What the table is actually drawing, so a test can assert the highlight rather than the
    /// call that produced it (ios-047).
    var headerCellAttributedTextForTesting: [NSAttributedString] {
        guard let table = headerTable else { return [] }
        return table.attributedCellsForTesting
    }
}

/// One `label: value` line in a key/value section.
private final class KeyValueRow: UIView {

    static let height: CGFloat = 30

    private let key = UILabel()
    private let value = UILabel()

    init(key: String, value: String, theme: OverlayTheme) {
        super.init(frame: .zero)
        self.key.text = key
        self.key.font = .overlay(ofSize: 11)
        self.value.text = value
        self.value.font = UIFont.overlayMono(ofSize: 11, weight: .regular)
        self.value.textAlignment = .right
        self.value.lineBreakMode = .byTruncatingMiddle
        addSubview(self.key)
        addSubview(self.value)
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        key.textColor = theme.muted.uiColor
        value.textColor = theme.foreground.uiColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 12
        key.frame = CGRect(x: inset, y: 0, width: bounds.width * 0.38 - inset, height: bounds.height)
        value.frame = CGRect(
            x: bounds.width * 0.38, y: 0, width: bounds.width * 0.62 - inset, height: bounds.height
        )
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.height)
    }
}

/// The cURL tab's Copy / Share pair (FR-027c: "copy/share the record as an equivalent cURL").
final class DetailActionsView: DetailSectionView {

    private let copyAction = UIButton(type: .custom)
    private let shareAction = UIButton(type: .custom)
    private let onCopyTapped: () -> Void
    private let onShareTapped: () -> Void

    init(theme: OverlayTheme, onCopy: @escaping () -> Void, onShare: @escaping () -> Void) {
        onCopyTapped = onCopy
        onShareTapped = onShare
        super.init(title: "", monospacedText: "", searchable: false, theme: theme, onCopy: { _ in })

        for (button, label, action) in [
            (copyAction, "Copy", #selector(handleCopyAction)),
            (shareAction, "Share", #selector(handleShareAction))
        ] {
            button.setTitle(label, for: .normal)
            button.titleLabel?.font = .overlay(ofSize: 13, weight: .semibold)
            button.layer.cornerRadius = OverlayTheme.Radius.medium
            button.addTarget(self, action: action, for: .touchUpInside)
            addSubview(button)
        }
        applyActionTheme(theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private func applyActionTheme(_ theme: OverlayTheme) {
        copyAction.backgroundColor = theme.accent.uiColor
        copyAction.setTitleColor(theme.textOnAccent.uiColor, for: .normal)
        shareAction.backgroundColor = theme.surfaceRaised.uiColor
        shareAction.setTitleColor(theme.foreground.uiColor, for: .normal)
    }

    override func apply(theme: OverlayTheme) {
        super.apply(theme: theme)
        applyActionTheme(theme)
    }

    @objc private func handleCopyAction() { onCopyTapped() }
    @objc private func handleShareAction() { onShareTapped() }

    /// Drives the pair's **Share** from a test — the overlay is not scriptable (ios-085). No copy
    /// twin: `DetailSectionView.simulateCopyForTesting` already exists and this class inherits it.
    func simulateShareForTesting() { handleShareAction() }

    override func height(forWidth width: CGFloat) -> CGFloat { 44 }

    override func layoutSubviews() {
        let gap: CGFloat = 10
        let width = (bounds.width - gap) / 2
        copyAction.frame = CGRect(x: 0, y: 0, width: width, height: 40)
        shareAction.frame = CGRect(x: width + gap, y: 0, width: width, height: 40)
    }

    func simulateCopyActionForTesting() { handleCopyAction() }
    func simulateShareActionForTesting() { handleShareAction() }
}

/// The request/response headers as a `KEY | VALUE` table (ios-046).
///
/// Matches Android's `SearchableHeaderTableSection` — a column-header strip, a fixed key column, a
/// rule between the columns, wrapping cells and a divider between rows, **and since ios-047 the
/// search half too**: matches are highlighted in place across keys and values, with the same
/// ▲/▼ navigation the body sections have. Android highlights rather than filters, and so does
/// this: a header table is short enough to scan, and hiding the rows that did not match takes
/// away the context that makes the one that did meaningful.
///
/// A `UIScrollView`, because the card is capped at 360 pt: past that the table scrolls inside
/// itself rather than pushing the Body section off the bottom of the detail screen. Same
/// mechanism the monospaced sections already use.
final class HeaderTableView: UIScrollView {

    /// Highlights search matches in place across keys and values (ios-047).
    ///
    /// The matches arrive as ranges into the section's `rawText` — the same `"key: value"` lines
    /// the copy button produces — so the only work here is mapping a range in that string back to
    /// the cell it came from. Positions are computed from `pairs`, never re-derived by searching
    /// the labels: two searches of the same text that disagree is exactly the bug this avoids.
    ///
    /// A match straddling `": "` or a line break is clipped into each cell it touches rather than
    /// dropped. It cannot be drawn as one run — the two halves are different labels — and silently
    /// losing a match the counter still counts would make the ▲/▼ stepper skip.
    func highlight(
        matches: [Range<String.Index>], current: Range<String.Index>?, in text: String,
        theme: OverlayTheme
    ) {
        guard !pairs.isEmpty else { return }

        func offsets(_ range: Range<String.Index>) -> Range<Int> {
            text.distance(from: text.startIndex, to: range.lowerBound)
                ..< text.distance(from: text.startIndex, to: range.upperBound)
        }
        let matchSpans = matches.map(offsets)
        let currentSpan = current.map(offsets)

        // Each pair occupies `key` + ": " + `value`, then a newline. Same construction as the
        // string itself, so the two cannot drift.
        var cursor = 0
        var spans: [(key: Range<Int>, value: Range<Int>)] = []
        for (key, value) in pairs {
            let keySpan = cursor..<(cursor + key.count)
            let valueStart = keySpan.upperBound + 2
            let valueSpan = valueStart..<(valueStart + value.count)
            spans.append((keySpan, valueSpan))
            cursor = valueSpan.upperBound + 1
        }

        var currentRow: Int?
        for (index, pair) in pairs.enumerated() {
            let span = spans[index]
            keyLabels[index].attributedText = attributed(
                pair.0, cellSpan: span.key, matches: matchSpans, current: currentSpan,
                font: Self.keyFont, theme: theme
            )
            valueLabels[index].attributedText = attributed(
                pair.1, cellSpan: span.value, matches: matchSpans, current: currentSpan,
                font: Self.valueFont, theme: theme
            )
            if let currentSpan = currentSpan,
               currentSpan.overlaps(span.key) || currentSpan.overlaps(span.value) {
                currentRow = index
            }
        }

        // Bring the current match on screen — a counter that moves while the table does not reads
        // as a stuck screen, the same reason the monospaced sections scroll.
        if let row = currentRow, stripes.indices.contains(row) {
            scrollRectToVisible(stripes[row].frame, animated: false)
        }
    }

    /// Key and value labels in reading order, as drawn. Test seam for ios-047.
    var attributedCellsForTesting: [NSAttributedString] {
        zip(keyLabels, valueLabels).flatMap { key, value -> [NSAttributedString] in
            [key.attributedText ?? NSAttributedString(string: key.text ?? ""),
             value.attributedText ?? NSAttributedString(string: value.text ?? "")]
        }
    }

    /// One cell, with the parts of it that fall inside a match given a background.
    private func attributed(
        _ cellText: String, cellSpan: Range<Int>, matches: [Range<Int>], current: Range<Int>?,
        font: UIFont, theme: OverlayTheme
    ) -> NSAttributedString {
        let result = NSMutableAttributedString(string: cellText, attributes: [
            .font: font, .foregroundColor: theme.foreground.uiColor
        ])
        for match in matches where match.overlaps(cellSpan) {
            let lower = max(match.lowerBound, cellSpan.lowerBound) - cellSpan.lowerBound
            let upper = min(match.upperBound, cellSpan.upperBound) - cellSpan.lowerBound
            guard upper > lower, upper <= cellText.count else { continue }
            let start = cellText.index(cellText.startIndex, offsetBy: lower)
            let end = cellText.index(cellText.startIndex, offsetBy: upper)
            let isCurrent = current == match
            result.addAttributes([
                .backgroundColor: isCurrent
                    ? theme.accent.uiColor
                    : theme.accent.withAlpha(0.25).uiColor,
                .foregroundColor: isCurrent ? theme.textOnAccent.uiColor : theme.foreground.uiColor
            ], range: NSRange(start..<end, in: cellText))
        }
        return result
    }

    /// What an empty header set says, and what the copy button then puts on the pasteboard.
    /// Kept as the wording the monospaced block used, so nothing downstream reads differently.
    static let emptyPlaceholder = "(none)"

    static let columnHeaderHeight: CGFloat = 20
    /// Wide enough for `Content-Length` on one line at 11 pt mono, capped as a fraction so a
    /// 320 pt screen does not end up with a value column too narrow to hold a URL fragment.
    private static let keyColumnMax: CGFloat = 116
    private static let cellInset: CGFloat = 10
    private static let cellPadding: CGFloat = 5
    private static let minimumRowHeight: CGFloat = 24

    private static let keyFont = UIFont.overlayMono(ofSize: 10.5, weight: .semibold)
    private static let valueFont = UIFont.overlayMono(ofSize: 10.5, weight: .regular)
    private static let columnTitleFont = UIFont.overlayMono(ofSize: 9, weight: .semibold)

    private let pairs: [(String, String)]
    private var theme: OverlayTheme

    private let columnHeader = UIView()
    private let keyColumnTitle = UILabel()
    private let valueColumnTitle = UILabel()
    private let columnRule = UIView()
    private let emptyLabel = UILabel()

    private var stripes: [UIView] = []
    private var keyLabels: [UILabel] = []
    private var valueLabels: [UILabel] = []
    private var rowRules: [UIView] = []

    init(pairs: [(String, String)], theme: OverlayTheme) {
        self.pairs = pairs
        self.theme = theme
        super.init(frame: .zero)
        showsVerticalScrollIndicator = false
        // The detail screen is itself a scroll view. Bouncing here would let a flick inside the
        // table rubber-band while the page stays put, which reads as a stuck screen.
        bounces = false

        if pairs.isEmpty {
            emptyLabel.text = Self.emptyPlaceholder
            emptyLabel.font = Self.valueFont
            emptyLabel.textAlignment = .center
            addSubview(emptyLabel)
        } else {
            buildColumnHeader()
            for (key, value) in pairs {
                let stripe = UIView()
                stripe.isUserInteractionEnabled = false
                addSubview(stripe)
                stripes.append(stripe)

                let keyLabel = UILabel()
                keyLabel.text = key
                keyLabel.font = Self.keyFont
                keyLabel.numberOfLines = 0
                addSubview(keyLabel)
                keyLabels.append(keyLabel)

                let valueLabel = UILabel()
                valueLabel.text = value
                valueLabel.font = Self.valueFont
                valueLabel.numberOfLines = 0
                addSubview(valueLabel)
                valueLabels.append(valueLabel)
            }
            // One rule between each pair of rows, none after the last: a trailing rule reads as a
            // row that failed to render.
            for _ in 0..<max(0, pairs.count - 1) {
                let rule = UIView()
                addSubview(rule)
                rowRules.append(rule)
            }
            addSubview(columnRule)
        }
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private func buildColumnHeader() {
        keyColumnTitle.text = "KEY"
        valueColumnTitle.text = "VALUE"
        for label in [keyColumnTitle, valueColumnTitle] {
            label.font = Self.columnTitleFont
            columnHeader.addSubview(label)
        }
        addSubview(columnHeader)
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        emptyLabel.textColor = theme.muted.uiColor
        columnHeader.backgroundColor = theme.surfaceRaised.uiColor
        keyColumnTitle.textColor = theme.muted.uiColor
        valueColumnTitle.textColor = theme.muted.uiColor
        columnRule.backgroundColor = theme.border.uiColor
        for rule in rowRules { rule.backgroundColor = theme.border.withAlpha(0.5).uiColor }
        // The key is the accent colour, as Android's is: in a table of mono text at one size it
        // is the only thing separating the two columns' *content* at a glance.
        for label in keyLabels { label.textColor = theme.accent.uiColor }
        for label in valueLabels { label.textColor = theme.foreground.uiColor }
        for (index, stripe) in stripes.enumerated() {
            stripe.backgroundColor = index % 2 == 0
                ? .clear
                : theme.surfaceRaised.withAlpha(0.5).uiColor
        }
    }

    /// The key column at this width — bounded so a narrow screen keeps a usable value column.
    private func keyColumnWidth(forWidth width: CGFloat) -> CGFloat {
        min(Self.keyColumnMax, max(72, width * 0.4))
    }

    /// Plain word wrapping is enough, including for a value with nowhere to break.
    ///
    /// The first version set `.byCharWrapping` on anything without a space, on the assumption
    /// that a 200-character bearer token would otherwise run past the column edge. Measured, that
    /// is not what happens: with `numberOfLines = 0` the layout manager breaks an unbreakable run
    /// at the container edge anyway, and word and character wrapping return the *same* height for
    /// it (125.30 pt for 200 `X`s in a 148 pt column). Where the two modes do differ — a value
    /// with spaces — character wrapping is simply worse, and is what produced `chars` /
    /// `et=utf-8` mid-token on the first render.
    ///
    /// So: no line-break mode is set, no paragraph style is passed here, and `boundingRect`
    /// agrees with what `UILabel` draws to within a tenth of a point on every case measured.
    private func cellHeight(_ text: String, font: UIFont, width: CGFloat) -> CGFloat {
        guard width > 0 else { return Self.minimumRowHeight }
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        return ceil(bounds.height)
    }

    /// Row heights at a given width, in order. The single source both `contentHeight(forWidth:)`
    /// and `layoutSubviews` measure from — two measurements that could disagree would put the
    /// rules between the wrong rows.
    private func rowHeights(forWidth width: CGFloat) -> [CGFloat] {
        let keyWidth = keyColumnWidth(forWidth: width) - Self.cellInset * 2
        let valueWidth = width - keyColumnWidth(forWidth: width) - Self.cellInset * 2
        return pairs.map { key, value in
            let tallest = max(
                cellHeight(key, font: Self.keyFont, width: keyWidth),
                cellHeight(value, font: Self.valueFont, width: valueWidth)
            )
            return max(Self.minimumRowHeight, tallest + Self.cellPadding * 2)
        }
    }

    /// What the section needs to show the whole table, before the card's cap is applied.
    func contentHeight(forWidth width: CGFloat) -> CGFloat {
        guard !pairs.isEmpty else { return 44 }
        return Self.columnHeaderHeight + rowHeights(forWidth: width).reduce(0, +)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width > 0 else { return }

        guard !pairs.isEmpty else {
            emptyLabel.frame = bounds
            contentSize = bounds.size
            return
        }

        let keyWidth = keyColumnWidth(forWidth: width)
        columnHeader.frame = CGRect(x: 0, y: 0, width: width, height: Self.columnHeaderHeight)
        keyColumnTitle.frame = CGRect(
            x: Self.cellInset, y: 0,
            width: keyWidth - Self.cellInset * 2, height: Self.columnHeaderHeight
        )
        valueColumnTitle.frame = CGRect(
            x: keyWidth + Self.cellInset, y: 0,
            width: max(0, width - keyWidth - Self.cellInset * 2), height: Self.columnHeaderHeight
        )

        var y = Self.columnHeaderHeight
        let heights = rowHeights(forWidth: width)
        for (index, height) in heights.enumerated() {
            stripes[index].frame = CGRect(x: 0, y: y, width: width, height: height)
            keyLabels[index].frame = CGRect(
                x: Self.cellInset, y: y + Self.cellPadding,
                width: keyWidth - Self.cellInset * 2, height: height - Self.cellPadding * 2
            )
            valueLabels[index].frame = CGRect(
                x: keyWidth + Self.cellInset, y: y + Self.cellPadding,
                width: max(0, width - keyWidth - Self.cellInset * 2),
                height: height - Self.cellPadding * 2
            )
            y += height
            if index < rowRules.count {
                rowRules[index].frame = CGRect(x: 0, y: y, width: width, height: hairline)
            }
        }

        // Spans the rows only, not the column-header strip, which draws its own edge.
        columnRule.frame = CGRect(
            x: keyWidth, y: 0, width: hairline, height: y
        )
        contentSize = CGSize(width: width, height: y)
        // Only scroll when there is something below the fold — an always-scrollable table
        // swallows the detail screen's own drag.
        isScrollEnabled = y > bounds.height
    }

    private var hairline: CGFloat { 1 / max(1, UIScreen.main.scale) }

    // MARK: - Test seams

    var pairCountForTesting: Int { pairs.count }
    var keyFramesForTesting: [CGRect] { keyLabels.map(\.frame) }
    var valueFramesForTesting: [CGRect] { valueLabels.map(\.frame) }
    var valueTextsForTesting: [String] { valueLabels.compactMap(\.text) }
    var columnTitlesForTesting: [String] {
        [keyColumnTitle.text, valueColumnTitle.text].compactMap { $0 }
    }
    var isEmptyForTesting: Bool { pairs.isEmpty }
    func rowHeightsForTesting(width: CGFloat) -> [CGFloat] { rowHeights(forWidth: width) }
}

#endif

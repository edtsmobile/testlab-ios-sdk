#if canImport(UIKit)
import UIKit

/// The pictures a response body links to, as a row of thumbnails (ios-171): Android's
/// `DetectedImagesSection`, a `LazyRow` of 96 dp cards, each a 64 dp picture over its file name.
///
/// Scrolls sideways, so forty images cost one row of the detail screen rather than forty, and a
/// tap opens the picture in `ImagePreviewSheet`. Only the cards near the visible ones are fetched:
/// a catalogue response can name a hundred images, and the tester may never scroll past five.
final class ResponseImageStrip: UIScrollView {

    static let cardWidth: CGFloat = 96
    static let spacing: CGFloat = 8
    /// 6 pt padding, the 64 pt picture, 4 pt, the 14 pt name, 6 pt padding.
    static let height: CGFloat = 94

    var onSelect: ((String) -> Void)?

    private(set) var cards: [ResponseImageCard] = []

    init(urls: [String], theme: OverlayTheme, loader: RemoteImageLoader = .shared) {
        super.init(frame: .zero)
        showsHorizontalScrollIndicator = false
        alwaysBounceHorizontal = false
        for url in urls {
            let card = ResponseImageCard(url: url, theme: theme, loader: loader)
            card.addTarget(self, action: #selector(handleTap(_:)), for: .touchUpInside)
            addSubview(card)
            cards.append(card)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        cards.forEach { $0.apply(theme: theme) }
    }

    @objc private func handleTap(_ sender: ResponseImageCard) {
        onSelect?(sender.url)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var x: CGFloat = 0
        for card in cards {
            card.frame = CGRect(x: x, y: 0, width: Self.cardWidth, height: bounds.height)
            x += Self.cardWidth + Self.spacing
        }
        contentSize = CGSize(width: max(0, x - Self.spacing), height: bounds.height)
        // What is on screen plus one screen either side: enough that a flick does not land on
        // empty cards, not so much that a long list fetches everything up front.
        let window = CGRect(
            x: contentOffset.x - bounds.width, y: 0, width: bounds.width * 3, height: bounds.height
        )
        for card in cards where card.frame.intersects(window) { card.loadIfNeeded() }
    }

    // MARK: - Test seams

    func simulateSelectForTesting(index: Int) {
        guard cards.indices.contains(index) else { return }
        OverlaySheetView.invokeTouchUpInsideForTesting(on: cards[index])
    }
}

/// One picture in the strip: its thumbnail, or a photo glyph until it arrives or when it cannot be
/// drawn, and its file name.
final class ResponseImageCard: UIControl {

    let url: String

    private let thumbnail = UIImageView()
    private let placeholder = UIImageView()
    private let name = UILabel()
    private let loader: RemoteImageLoader
    private var requested = false

    init(url: String, theme: OverlayTheme, loader: RemoteImageLoader) {
        self.url = url
        self.loader = loader
        super.init(frame: .zero)
        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1

        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = OverlayTheme.Radius.small
        placeholder.contentMode = .center
        placeholder.image = OverlayGlyph.photo.image(size: CGSize(width: 20, height: 20))

        let fileName = ResponseImageURLs.fileName(of: url, fallback: "image")
        name.text = fileName
        name.font = UIFont.overlayMono(ofSize: 10, weight: .regular)
        name.textAlignment = .center
        name.lineBreakMode = .byTruncatingTail

        [thumbnail, placeholder, name].forEach {
            $0.isUserInteractionEnabled = false
            addSubview($0)
        }
        isAccessibilityElement = true
        accessibilityLabel = "Image \(fileName)"
        accessibilityTraits = [.button, .image]
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        backgroundColor = theme.surface.uiColor
        layer.borderColor = theme.border.uiColor.cgColor
        thumbnail.backgroundColor = theme.background.uiColor
        placeholder.tintColor = theme.muted.uiColor
        name.textColor = theme.foreground.uiColor
    }

    /// Fetches the thumbnail once; later calls do nothing, whatever the first one's outcome.
    func loadIfNeeded() {
        guard !requested else { return }
        requested = true
        let pixels = 64 * max(1, window?.screen.scale ?? UIScreen.main.scale)
        loader.load(url, maxPixelSize: pixels) { [weak self] image in
            guard let self = self, let image = image else { return }
            self.thumbnail.image = image
            self.placeholder.isHidden = true
        }
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pad: CGFloat = 6
        thumbnail.frame = CGRect(x: pad, y: pad, width: bounds.width - pad * 2, height: 64)
        placeholder.frame = thumbnail.frame
        name.frame = CGRect(
            x: pad, y: thumbnail.frame.maxY + 4, width: bounds.width - pad * 2, height: 14
        )
    }

    // MARK: - Test seams

    var nameForTesting: String? { name.text }
    var hasThumbnailForTesting: Bool { thumbnail.image != nil }
    var wasRequestedForTesting: Bool { requested }
}

#endif

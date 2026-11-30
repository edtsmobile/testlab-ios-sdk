#if canImport(UIKit)
import UIKit

/// One response picture, large, with where it came from (ios-171): Android's
/// `ImagePreviewBottomSheet`.
///
/// Opened from a thumbnail in the Response tab's strip, and from a drawn image body on the General
/// and Response tabs. Top to bottom, as Android: an `IMAGE PREVIEW` eyebrow over the file name
/// with share and close beside it, the picture fitted in a card, the `IMAGE SOURCE URL` in full and
/// selectable, then **Copy URL** and **Open Link**.
///
/// Share sends the picture once it is drawn and the URL before then, as Android falls back to
/// sharing the URL when it cannot get the bytes.
final class ImagePreviewSheet: TrayContainerView {

    let url: String

    var onShareImage: ((UIImage) -> Void)?
    var onShareText: ((String) -> Void)?
    var onCopyURL: ((String) -> Void)?
    var onOpenURL: ((String) -> Void)?

    private let eyebrow = UILabel()
    private let fileName = UILabel()
    private let shareButton = UIButton(type: .custom)
    private let closeButton = UIButton(type: .custom)
    private let imageCard = UIView()
    private let imageView = UIImageView()
    private let placeholder = UILabel()
    private let sourceBox = UIView()
    private let sourceTitle = UILabel()
    private let sourceText = UITextView()
    private let copyButton = UIButton(type: .custom)
    private let openButton = UIButton(type: .custom)

    /// - Parameter image: the picture when it is already in hand (a drawn image body); otherwise
    ///   it is fetched from `url`.
    init(url: String, image: UIImage?, theme: OverlayTheme, loader: RemoteImageLoader = .shared) {
        self.url = url
        super.init(frame: .zero)

        eyebrow.text = "IMAGE PREVIEW"
        eyebrow.font = UIFont.overlayMono(ofSize: 10, weight: .bold)
        fileName.text = ResponseImageURLs.fileName(of: url, fallback: "Image Preview")
        fileName.font = UIFont.overlayMono(ofSize: 14, weight: .semibold)
        fileName.lineBreakMode = .byTruncatingTail

        for (button, glyph, label, action) in [
            (shareButton, OverlayGlyph.share, "Share Image", #selector(handleShare)),
            (closeButton, OverlayGlyph.close, "Close preview", #selector(handleClose))
        ] {
            button.setImage(glyph.image(size: CGSize(width: 18, height: 18)), for: .normal)
            button.accessibilityLabel = label
            button.addTarget(self, action: action, for: .touchUpInside)
        }

        imageCard.layer.cornerRadius = OverlayTheme.Radius.medium
        imageCard.layer.borderWidth = 1
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = OverlayTheme.Radius.small
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = "Full preview of \(fileName.text ?? "")"
        placeholder.font = .overlay(ofSize: 12)
        placeholder.textAlignment = .center
        placeholder.numberOfLines = 0
        imageCard.addSubview(imageView)
        imageCard.addSubview(placeholder)

        sourceBox.layer.cornerRadius = OverlayTheme.Radius.small
        sourceBox.layer.borderWidth = 1
        sourceTitle.text = "IMAGE SOURCE URL"
        sourceTitle.font = UIFont.overlayMono(ofSize: 9, weight: .bold)
        sourceText.text = url
        sourceText.font = UIFont.overlayMono(ofSize: 11, weight: .regular)
        sourceText.isEditable = false
        sourceText.isSelectable = true
        sourceText.isScrollEnabled = false
        sourceText.backgroundColor = .clear
        sourceText.textContainerInset = .zero
        sourceText.textContainer.lineFragmentPadding = 0
        sourceBox.addSubview(sourceTitle)
        sourceBox.addSubview(sourceText)

        copyButton.setTitle("Copy URL", for: .normal)
        copyButton.setImage(OverlayGlyph.copy.image(size: CGSize(width: 14, height: 14)), for: .normal)
        copyButton.imageEdgeInsets = UIEdgeInsets(top: 0, left: -6, bottom: 0, right: 0)
        copyButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)
        copyButton.layer.borderWidth = 1
        copyButton.addTarget(self, action: #selector(handleCopy), for: .touchUpInside)
        openButton.setTitle("Open Link", for: .normal)
        openButton.addTarget(self, action: #selector(handleOpen), for: .touchUpInside)
        for button in [copyButton, openButton] {
            button.titleLabel?.font = UIFont.overlayMono(ofSize: 12, weight: .regular)
            button.layer.cornerRadius = OverlayTheme.Radius.small
        }

        [eyebrow, fileName, shareButton, closeButton, imageCard, sourceBox, copyButton, openButton]
            .forEach(contentView.addSubview)
        apply(theme: theme)

        if let image = image {
            show(image)
        } else {
            placeholder.text = "Loading…"
            loader.load(url) { [weak self] image in
                guard let self = self else { return }
                if let image = image {
                    self.show(image)
                } else {
                    self.placeholder.text = "The image could not be loaded."
                }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private func show(_ image: UIImage) {
        imageView.image = image
        placeholder.isHidden = true
    }

    func apply(theme: OverlayTheme) {
        applyTrayTheme(theme)
        eyebrow.textColor = theme.muted.uiColor
        fileName.textColor = theme.foreground.uiColor
        shareButton.tintColor = theme.muted.uiColor
        closeButton.tintColor = theme.muted.uiColor
        imageCard.backgroundColor = theme.surface.uiColor
        imageCard.layer.borderColor = theme.border.uiColor.cgColor
        placeholder.textColor = theme.muted.uiColor
        sourceBox.backgroundColor = theme.surface.withAlpha(0.5).uiColor
        sourceBox.layer.borderColor = theme.border.uiColor.cgColor
        sourceTitle.textColor = theme.muted.uiColor
        sourceText.textColor = theme.foreground.uiColor
        copyButton.setTitleColor(theme.accent.uiColor, for: .normal)
        copyButton.tintColor = theme.accent.uiColor
        copyButton.layer.borderColor = theme.border.uiColor.cgColor
        openButton.backgroundColor = theme.accent.uiColor
        openButton.setTitleColor(theme.textOnAccent.uiColor, for: .normal)
    }

    @objc private func handleShare() {
        if let image = imageView.image {
            onShareImage?(image)
        } else {
            onShareText?(url)
        }
    }

    @objc private func handleClose() { closeTray() }
    @objc private func handleCopy() { onCopyURL?(url) }
    @objc private func handleOpen() { onOpenURL?(url) }

    // MARK: - Layout

    private static let side: CGFloat = 16
    private static let gap: CGFloat = 14
    private static let headerHeight: CGFloat = 40
    private static let buttonHeight: CGFloat = 40
    /// Android's `heightIn(min = 200.dp, max = 340.dp)`.
    private static let imageHeights: ClosedRange<CGFloat> = 200...340

    private func sourceTextHeight(forWidth width: CGFloat) -> CGFloat {
        ceil(sourceText.sizeThatFits(CGSize(width: width - 20, height: .greatestFiniteMagnitude)).height)
    }

    private func sourceBoxHeight(forWidth width: CGFloat) -> CGFloat {
        10 + 12 + 4 + sourceTextHeight(forWidth: width) + 10
    }

    /// Everything but the picture, so the picture can take what is left up to its 340 pt.
    private func fixedHeight(forWidth width: CGFloat) -> CGFloat {
        let inner = width - Self.side * 2
        return TrayContainerView.contentTop + Self.headerHeight + Self.gap
            + Self.gap + sourceBoxHeight(forWidth: inner)
            + Self.gap + Self.buttonHeight + 32 + safeAreaInsets.bottom
    }

    private func imageHeight(forWidth width: CGFloat) -> CGFloat {
        let room = bounds.height * 0.9 - fixedHeight(forWidth: width)
        return min(Self.imageHeights.upperBound, max(Self.imageHeights.lowerBound, room))
    }

    override func panelHeight(forWidth width: CGFloat) -> CGFloat {
        fixedHeight(forWidth: width) + imageHeight(forWidth: width)
    }

    override func layoutTrayContents() {
        let width = contentView.bounds.width
        let inner = width - Self.side * 2
        var y = TrayContainerView.contentTop

        closeButton.frame = CGRect(x: width - Self.side - 36, y: y + 2, width: 36, height: 36)
        shareButton.frame = CGRect(x: closeButton.frame.minX - 36, y: y + 2, width: 36, height: 36)
        let textWidth = max(0, shareButton.frame.minX - 8 - Self.side)
        eyebrow.frame = CGRect(x: Self.side, y: y + 2, width: textWidth, height: 14)
        fileName.frame = CGRect(x: Self.side, y: y + 18, width: textWidth, height: 20)
        y += Self.headerHeight + Self.gap

        imageCard.frame = CGRect(x: Self.side, y: y, width: inner, height: imageHeight(forWidth: width))
        imageView.frame = imageCard.bounds.insetBy(dx: 8, dy: 8)
        placeholder.frame = imageCard.bounds.insetBy(dx: 16, dy: 16)
        y = imageCard.frame.maxY + Self.gap

        sourceBox.frame = CGRect(x: Self.side, y: y, width: inner, height: sourceBoxHeight(forWidth: inner))
        sourceTitle.frame = CGRect(x: 10, y: 10, width: inner - 20, height: 12)
        sourceText.frame = CGRect(
            x: 10, y: sourceTitle.frame.maxY + 4, width: inner - 20,
            height: sourceTextHeight(forWidth: inner)
        )
        y = sourceBox.frame.maxY + Self.gap

        let buttonWidth = (inner - 8) / 2
        copyButton.frame = CGRect(x: Self.side, y: y, width: buttonWidth, height: Self.buttonHeight)
        openButton.frame = CGRect(
            x: copyButton.frame.maxX + 8, y: y, width: buttonWidth, height: Self.buttonHeight
        )
    }

    // MARK: - Test seams

    var fileNameForTesting: String? { fileName.text }
    var sourceTextForTesting: String? { sourceText.text }
    var imageForTesting: UIImage? { imageView.image }
    var placeholderTextForTesting: String? { placeholder.isHidden ? nil : placeholder.text }
    var buttonTitlesForTesting: [String] { [copyButton, openButton].compactMap { $0.title(for: .normal) } }
    func simulateShareForTesting() { OverlaySheetView.invokeTouchUpInsideForTesting(on: shareButton) }
    func simulateCloseForTesting() { OverlaySheetView.invokeTouchUpInsideForTesting(on: closeButton) }
    func simulateCopyForTesting() { OverlaySheetView.invokeTouchUpInsideForTesting(on: copyButton) }
    func simulateOpenForTesting() { OverlaySheetView.invokeTouchUpInsideForTesting(on: openButton) }
}

#endif

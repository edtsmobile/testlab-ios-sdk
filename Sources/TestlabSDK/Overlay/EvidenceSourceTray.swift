#if canImport(UIKit)
import UIKit

/// Where a bug report's evidence comes from: the one `+ Add` on the report opens this (ios-106).
///
/// Android replaced two side-by-side add buttons with one entry and a Gallery / Capture Library
/// menu (`23df289`). `design/mobile-sdk-qa.html` is silent on this screen, so the capability is
/// ported and the arrangement is iOS's own: the shared tray (ios-054) with two rows. It is not a
/// `UIAlertController`, for R17's reason: no presenting controller is needed.
///
/// **The photo row says why it can't be used rather than disappearing** (FR-050b): "Needs iOS 14"
/// on iOS 13, "Report full" when there's no room. The capture row always works, because the
/// picker is also where a capture comes *off* the report.
final class EvidenceSourceTray: TrayContainerView {

    enum Source { case photoLibrary, captureLibrary }

    var onChoose: ((Source) -> Void)?

    private let title = UILabel()
    private let photoRow: SourceRow
    private let captureRow: SourceRow

    init(photoState: BugReportView.PhotoLibraryState, theme: OverlayTheme) {
        photoRow = SourceRow(title: "Photo library", detail: photoState.detail)
        captureRow = SourceRow(title: "Capture library", detail: nil)
        super.init(frame: .zero)
        title.text = "Add evidence"
        title.font = .overlay(ofSize: 15, weight: .semibold)
        photoRow.isEnabled = photoState.isEnabled
        photoRow.accessibilityHint = photoState.detail
        photoRow.addTarget(self, action: #selector(handlePhoto), for: .touchUpInside)
        captureRow.addTarget(self, action: #selector(handleCapture), for: .touchUpInside)
        [title, photoRow, captureRow].forEach(contentView.addSubview)
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        applyTrayTheme(theme)
        title.textColor = theme.foreground.uiColor
        [photoRow, captureRow].forEach { $0.apply(theme: theme) }
    }

    @objc private func handlePhoto() { onChoose?(.photoLibrary) }
    @objc private func handleCapture() { onChoose?(.captureLibrary) }

    override func panelHeight(forWidth width: CGFloat) -> CGFloat {
        56 + (SourceRow.height + 8) * 2 + 8 + safeAreaInsets.bottom
    }

    override func layoutTrayContents() {
        let side: CGFloat = 16
        let width = contentView.bounds.width - side * 2
        title.frame = CGRect(x: side, y: 24, width: width, height: 24)
        photoRow.frame = CGRect(x: side, y: 56, width: width, height: SourceRow.height)
        captureRow.frame = CGRect(
            x: side, y: photoRow.frame.maxY + 8, width: width, height: SourceRow.height
        )
    }

    // MARK: - Test seams

    var isPhotoRowEnabledForTesting: Bool { photoRow.isEnabled }
    var photoRowDetailForTesting: String? { photoRow.detailForTesting }
    func simulateChooseForTesting(_ source: Source) {
        source == .photoLibrary ? handlePhoto() : handleCapture()
    }
}

/// One source: a name, and on the trailing edge the reason it can't be used, if there is one.
private final class SourceRow: UIControl {

    static let height: CGFloat = 48

    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private var theme: OverlayTheme = .devDark

    init(title: String, detail: String?) {
        super.init(frame: .zero)
        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1
        titleLabel.text = title
        titleLabel.font = .overlay(ofSize: 14, weight: .semibold)
        detailLabel.text = detail
        detailLabel.font = .overlay(ofSize: 12)
        detailLabel.textAlignment = .right
        [titleLabel, detailLabel].forEach(addSubview)
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    override var isEnabled: Bool {
        didSet { refresh() }
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.surface.uiColor
        layer.borderColor = theme.border.uiColor.cgColor
        detailLabel.textColor = theme.muted.uiColor
        refresh()
    }

    private func refresh() {
        titleLabel.textColor = isEnabled ? theme.foreground.uiColor : theme.muted.uiColor
        accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 14
        titleLabel.frame = CGRect(x: inset, y: 0, width: bounds.width * 0.55, height: bounds.height)
        detailLabel.frame = CGRect(
            x: titleLabel.frame.maxX, y: 0,
            width: bounds.width - titleLabel.frame.maxX - inset, height: bounds.height
        )
    }

    var detailForTesting: String? { detailLabel.text }
}

#endif

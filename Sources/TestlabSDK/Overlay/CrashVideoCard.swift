#if canImport(UIKit)
import UIKit

/// The crash's last seconds, at the top of its report (ios-125). The report is the same view in
/// the tray that appears on the next launch and in crash history, so both get it.
///
/// Android's `CrashBottomSheetContent` recording card: a frame of the video, how long it is, and
/// a tap to play it full screen. Three states, and each one says what it is:
///
/// - **video:** the `.recording` capture whose id is the crash's id (ios-060);
/// - **compiling:** its ring was claimed and is becoming an MP4 right now, about a second;
/// - **none:** why there is no video. A card that simply was not there would leave a tester who
///   knows the dashcam exists wondering whether it failed (FR-050b).
final class CrashVideoCard: UIControl {

    enum State: Equatable {
        case video(ScreenCapture)
        case compiling
        case none(String)
    }

    /// Where a crash's video stands, read from the store and the dashcam's claims.
    static func state(for crash: CrashReport) -> State {
        guard let store = TestlabSDKCore.shared.deviceStore else { return .none(noRecordingReason) }
        if let video = store.captures.all.first(where: {
            $0.captureId == crash.crashId && $0.type == .recording
        }) {
            return .video(video)
        }
        let claim = DashcamRing.claimsDirectory(base: store.directory)
            .appendingPathComponent(crash.crashId.uuidString)
        if FileManager.default.fileExists(atPath: claim.path) { return .compiling }
        return .none(noRecordingReason)
    }

    /// What to say when there is no video. The two cases a tester can act on differ: the host
    /// turned the dashcam off, or it was on and nothing was kept (the permission was declined,
    /// the crash came before the first frame, or this ran on a simulator, where ReplayKit
    /// delivers nothing).
    static var noRecordingReason: String {
        TestlabSDKCore.shared.activeConfig?.enableScreenRecording == false
            ? "Screen recording is off in this app, so there is no video."
            : "No recording was saved for this crash."
    }

    static let height: CGFloat = 88

    var onPlay: ((URL) -> Void)?

    /// What the card shows. Not `state`, which is `UIControl`'s own.
    private(set) var recording: State = .none("")
    private let thumbnailBox = UIView()
    private let thumbnail = UIImageView()
    private let playIcon = UIImageView()
    private let spinner: UIActivityIndicatorView
    private let title = UILabel()
    private let subtitle = UILabel()
    private var theme: OverlayTheme

    init(theme: OverlayTheme) {
        self.theme = theme
        if #available(iOS 13.0, *) {
            spinner = UIActivityIndicatorView(style: .medium)
        } else {
            spinner = UIActivityIndicatorView(style: .gray)
        }
        super.init(frame: .zero)
        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1
        thumbnailBox.layer.cornerRadius = OverlayTheme.Radius.small
        thumbnailBox.clipsToBounds = true
        thumbnailBox.isUserInteractionEnabled = false
        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        playIcon.image = OverlayGlyph.play.image(size: CGSize(width: 18, height: 18))
        playIcon.contentMode = .scaleAspectFit
        spinner.hidesWhenStopped = true
        title.text = "Crash recording"
        title.font = .overlay(ofSize: 13, weight: .semibold)
        subtitle.font = .overlay(ofSize: 11)
        subtitle.numberOfLines = 2
        [thumbnail, playIcon, spinner].forEach(thumbnailBox.addSubview)
        [thumbnailBox, title, subtitle].forEach(addSubview)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.surface.uiColor
        layer.borderColor = theme.border.uiColor.cgColor
        thumbnailBox.backgroundColor = theme.surfaceHighest.uiColor
        playIcon.tintColor = .white
        spinner.color = theme.muted.uiColor
        title.textColor = theme.foreground.uiColor
        subtitle.textColor = theme.muted.uiColor
    }

    func show(_ state: State) {
        guard state != recording else { return }
        recording = state
        thumbnail.image = nil
        switch state {
        case .video(let capture):
            subtitle.text = CaptureThumbnail.duration(capture) + " · "
                + CaptureLibraryView.bytes(capture.byteSize) + " · tap to play"
            playIcon.isHidden = false
            spinner.stopAnimating()
            isEnabled = true
            accessibilityLabel = "Play the crash recording"
            CaptureThumbnail.load(capture, into: thumbnail)
        case .compiling:
            subtitle.text = "Preparing the recording…"
            playIcon.isHidden = true
            spinner.startAnimating()
            isEnabled = false
        case .none(let reason):
            subtitle.text = reason
            playIcon.isHidden = true
            spinner.stopAnimating()
            isEnabled = false
        }
        setNeedsLayout()
    }

    @objc private func handleTap() {
        guard case .video(let capture) = recording else { return }
        onPlay?(URL(fileURLWithPath: capture.localPath))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 12
        thumbnailBox.frame = CGRect(x: inset, y: 8, width: 40, height: bounds.height - 16)
        thumbnail.frame = thumbnailBox.bounds
        playIcon.frame = CGRect(
            x: (thumbnailBox.bounds.width - 18) / 2, y: (thumbnailBox.bounds.height - 18) / 2,
            width: 18, height: 18
        )
        spinner.center = CGPoint(x: thumbnailBox.bounds.midX, y: thumbnailBox.bounds.midY)
        let textX = thumbnailBox.frame.maxX + 12
        let textWidth = max(0, bounds.width - textX - inset)
        title.frame = CGRect(x: textX, y: 18, width: textWidth, height: 18)
        subtitle.frame = CGRect(x: textX, y: 38, width: textWidth, height: 32)
    }

    // MARK: - Test seams

    var subtitleForTesting: String? { subtitle.text }
    var hasThumbnailForTesting: Bool { thumbnail.image != nil }
    var isSpinningForTesting: Bool { spinner.isAnimating }
    func simulateTapForTesting() { OverlaySheetView.invokeTouchUpInsideForTesting(on: self) }
}
#endif

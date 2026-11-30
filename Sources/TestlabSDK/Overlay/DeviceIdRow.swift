#if canImport(UIKit)
import UIKit

/// FR-028's copyable device ID, under the sheet's connection row (ios-039).
///
/// `design/mobile-sdk-qa.html` has no device-ID element at all — grepped, zero hits — so this
/// follows the 2026-08-10 rule for a silent design: the spec governs, built from the design's own
/// vocabulary (a bordered surface row, a mono value, a pill action), and placed where Android
/// already puts it — `DeviceIdRow` immediately below `ConnectionBanner` in `DashboardScreen.kt`.
/// A tester reading the desktop's allowlist instructions looks at the connection row; the ID
/// belongs in their eyeline, not at the bottom of a scrolling scanner sheet.
final class DeviceIdRow: UIView {

    static let height: CGFloat = 28

    /// How long the button says "Copied" before returning to "Copy". Android's `DeviceIdRow`
    /// uses the same 1.5 s, and the two SDKs' testers should not learn two timings.
    static let copiedFeedbackDuration: TimeInterval = 1.5

    private let caption = UILabel()
    private let value = UILabel()
    private let copyButton = UIButton(type: .custom)
    private let copyIcon = UIImageView()
    private let copyTitle = UILabel()

    private var theme: OverlayTheme
    private var resetTimer: Timer?
    private(set) var isShowingCopied = false

    /// The clipboard write, injectable so a test can assert what would be copied without touching
    /// the simulator's shared pasteboard — which other tests read.
    var writeToPasteboard: (String) -> Void = { UIPasteboard.general.string = $0 }

    /// After a copy (ios-144), so the overlay can toast Android's "Device ID copied to clipboard".
    /// The button's own "Copied" stays too: it is where the finger is.
    var onCopied: (() -> Void)?

    init(theme: OverlayTheme) {
        self.theme = theme
        super.init(frame: .zero)

        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1

        // Letter-spaced, like every other all-caps caption in the overlay (the summary strip's
        // TOTAL / SUCCESS / ERRORS).
        caption.attributedText = NSAttributedString(
            string: "DEVICE ID",
            attributes: [
                .kern: 1,
                .font: UIFont.overlay(ofSize: 9, weight: .bold)
            ]
        )

        value.font = UIFont.overlayMono(ofSize: 11, weight: .regular)
        value.lineBreakMode = .byTruncatingTail
        value.text = TestlabSDK.deviceId

        copyTitle.font = .overlay(ofSize: 10, weight: .bold)
        copyButton.layer.cornerRadius = 8
        copyButton.accessibilityLabel = "Copy device ID"
        copyButton.addTarget(self, action: #selector(handleCopy), for: .touchUpInside)
        [copyIcon, copyTitle].forEach(copyButton.addSubview)

        [caption, value, copyButton].forEach(addSubview)
        applyCopyState()
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    deinit { resetTimer?.invalidate() }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        // `surfaceRaised`, not `surface`: the header it sits in is already `surface`, and a row
        // painted the same colour disappears — the defect found in a render at the session chip.
        backgroundColor = theme.surfaceRaised.uiColor
        layer.borderColor = theme.border.uiColor.cgColor
        caption.textColor = theme.muted.uiColor
        value.textColor = theme.accent.uiColor
        applyCopyState()
    }

    /// Re-read rather than cached: `TestlabSDK.deviceId` is stable for the install, but the row is
    /// built before `start` in some orders and would otherwise keep whatever it saw first.
    func refresh() {
        value.text = TestlabSDK.deviceId
        setNeedsLayout()
    }

    @objc private func handleCopy() {
        writeToPasteboard(TestlabSDK.deviceId)
        isShowingCopied = true
        applyCopyState()
        onCopied?()

        resetTimer?.invalidate()
        resetTimer = Timer.scheduledTimer(
            withTimeInterval: Self.copiedFeedbackDuration, repeats: false
        ) { [weak self] _ in
            self?.isShowingCopied = false
            self?.applyCopyState()
        }
    }

    /// Every property re-applied on every call, with no "same value, skip it" guard — the guard
    /// that ate `CrashSyncStatusView`'s first render at ios-037 compared against a default that
    /// `init` had just set to the same value.
    private func applyCopyState() {
        let tint = isShowingCopied ? theme.success : theme.accent
        copyTitle.text = isShowingCopied ? "Copied" : "Copy"
        copyTitle.textColor = tint.uiColor
        copyIcon.image = (isShowingCopied ? OverlayGlyph.tick : .copy)
            .image(size: CGSize(width: 12, height: 12))
        copyIcon.tintColor = tint.uiColor
        copyButton.backgroundColor = isShowingCopied
            ? tint.withAlpha(0.15).uiColor
            : theme.surfaceHighest.uiColor
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 10

        caption.frame = CGRect(
            x: inset, y: 0,
            width: ceil(caption.intrinsicContentSize.width), height: bounds.height
        )

        let titleWidth = ceil(copyTitle.intrinsicContentSize.width)
        let buttonWidth = 12 + 4 + titleWidth + 20
        copyButton.frame = CGRect(
            x: max(0, bounds.width - inset - buttonWidth), y: 4,
            width: buttonWidth, height: max(0, bounds.height - 8)
        )
        copyIcon.frame = CGRect(x: 10, y: (copyButton.bounds.height - 12) / 2, width: 12, height: 12)
        copyTitle.frame = CGRect(
            x: 26, y: 0, width: titleWidth, height: copyButton.bounds.height
        )

        let valueX = caption.frame.maxX + 10
        value.frame = CGRect(
            x: valueX, y: 0,
            width: max(0, copyButton.frame.minX - 8 - valueX), height: bounds.height
        )
    }

    // MARK: - Test seams

    func simulateCopyTapForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: copyButton)
    }

    var valueTextForTesting: String? { value.text }
    var copyTitleForTesting: String? { copyTitle.text }
    var captionFrameForTesting: CGRect { caption.frame }
    var valueFrameForTesting: CGRect { value.frame }
    var copyButtonFrameForTesting: CGRect { copyButton.frame }

    /// Fires the pending reset without waiting 1.5 s of wall clock.
    func expireCopiedFeedbackForTesting() {
        guard let timer = resetTimer, timer.isValid else { return }
        timer.fire()
    }
}

#endif

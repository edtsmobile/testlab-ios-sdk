#if canImport(UIKit)
import UIKit

/// The overlay sheet (FR-027f): a partial-height panel, expandable to full screen, dismissible by
/// gesture **or** by an explicit close control.
///
/// Both dismissal routes are required, not alternatives — a gesture-only sheet is unusable with
/// VoiceOver, and a button-only one fights every muscle memory iOS has trained.
///
/// Geometry follows `design/mobile-sdk-qa.html`'s `.sdk-overlay`: 50% height open, 100% expanded,
/// 16 pt top corners that square off at full screen.
final class OverlaySheetView: UIView {

    /// Called when the sheet has finished leaving the screen, so the controller can hide the
    /// window and bring the FAB back.
    var onDismissed: (() -> Void)?

    private let handle = UIView()
    private let header = UIView()
    private let brandMark = UIView()
    private let brandGlyph = UIImageView()
    private let brandName = UILabel()
    private let brandVersion = UILabel()
    // No screenshot or "File a bug" button (ios-150, the owner): both are on the FAB's speed dial,
    // and Android's header has neither.
    private let libraryButton = UIButton(type: .custom)
    private let themeButton = UIButton(type: .custom)
    private let crashButton = UIButton(type: .custom)
    private let closeButton = UIButton(type: .custom)
    private let separator = UIView()
    private let connectionRow = UIControl()
    private let connectionDot = UIView()
    private let connectionLabel = UILabel()
    /// FR-028, under the connection row — where Android puts it and where a tester registering
    /// this device on the desktop's allowlist is already looking (ios-039).
    private let deviceIdRow: DeviceIdRow

    /// Where the feature content goes. ios-009's inspector tabs mount here; ios-008 fills it with
    /// `OverlayStatusView`.
    let content = UIView()

    /// The running test case (FR-012b), between the connection row and the tabs — where
    /// `design/mobile-sdk-qa.html` puts it. Takes its height from `content`, so the inspector
    /// shrinks rather than being overlapped.
    let testBanner: ActiveTestBanner

    /// Read-only archive mode (FR-027d). Above the content for the same reason, and above the test
    /// banner because it changes what everything below it *means*.
    let readOnlyBanner: ReadOnlyBanner

    /// Paused capture (FR-027, FR-050b). **Topmost of the three**: an archive is about which
    /// session is on screen and a test case about what the tester is doing, but a pause is about
    /// whether the SDK is recording at all — it changes what every list below it means, including
    /// the other two banners'.
    let pausedBanner: CapturePausedBanner

    /// The design's session chip: which session is on screen, and the way into its history.
    private let sessionChip = UIControl()
    private let sessionDot = UIView()
    private let sessionLabel = UILabel()

    /// Opens session history (FR-027d).
    var onSessionTapped: (() -> Void)?

    private var theme: OverlayTheme
    private(set) var detent: OverlaySheetDetent = .dismissed
    private var dragStartDetent: OverlaySheetDetent = .dismissed

    var onThemeToggle: (() -> Void)?
    /// The device ID was copied (ios-144); the controller toasts it.
    var onDeviceIdCopied: (() -> Void)? {
        get { deviceIdRow.onCopied }
        set { deviceIdRow.onCopied = newValue }
    }
    /// The mode in force (ios-133). The controller sets it; the header only shows it.
    var themeMode: TestlabSDKThemeMode = TestlabSDKConfig.defaultThemeMode {
        didSet { refreshThemeButton() }
    }

    /// The icon shows the mode a tap switches *to*, which is what a toggle's affordance should
    /// say; showing the current state instead reads as a status light, not a control. Three modes
    /// now (Android's cycle): from dark the tap goes to `system` (half and half), from `system` to
    /// light (sun), from light to dark (moon).
    private func refreshThemeButton() {
        let icon: OverlayGlyph
        switch themeMode.next {
        case .system: icon = .auto
        case .light: icon = .sun
        case .dark: icon = .moon
        }
        themeButton.setImage(icon.image(size: CGSize(width: 14, height: 14)), for: .normal)
        themeIconForTesting = icon
        themeButton.accessibilityValue = OverlaySheetView.spokenName(of: themeMode)
    }

    static func spokenName(of mode: TestlabSDKThemeMode) -> String {
        switch mode {
        case .system: return "Follow system"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    private(set) var themeIconForTesting: OverlayGlyph?

    init(theme: OverlayTheme) {
        self.theme = theme
        self.deviceIdRow = DeviceIdRow(theme: theme)
        self.testBanner = ActiveTestBanner(theme: theme)
        self.readOnlyBanner = ReadOnlyBanner(theme: theme)
        self.pausedBanner = CapturePausedBanner(theme: theme)
        super.init(frame: .zero)
        build()
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    // MARK: - Building

    private func build() {
        layer.cornerRadius = OverlayTheme.Radius.extraLarge
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer.borderWidth = 1
        clipsToBounds = true

        handle.layer.cornerRadius = 2.5
        handle.isUserInteractionEnabled = false
        addSubview(handle)

        // The mark *is* the tile now (ios-043): `BrandMark` draws its own rounded blue
        // gradient, so the accent square this used to sit inside would be a second tile behind
        // the first. The container stays only because the header's layout measures from it.
        brandGlyph.contentMode = .scaleAspectFit
        brandGlyph.image = BrandMark.image(size: CGSize(width: 30, height: 30))
        brandMark.addSubview(brandGlyph)

        brandName.text = "Test Lab"
        brandName.font = .overlay(ofSize: 16, weight: .bold)

        brandVersion.text = "SDK v\(TestlabSDKVersion.publicAPI)"
        brandVersion.font = UIFont.overlayMono(ofSize: 10, weight: .regular)

        libraryButton.setImage(OverlayGlyph.photo.image(size: CGSize(width: 14, height: 14)), for: .normal)
        libraryButton.accessibilityLabel = "Capture library"
        libraryButton.addTarget(self, action: #selector(handleLibraryTap), for: .touchUpInside)

        themeButton.addTarget(self, action: #selector(handleThemeTap), for: .touchUpInside)
        themeButton.accessibilityLabel = "Switch theme"

        // The design's `crashHistHeaderBtn` — its own header control, beside the theme toggle and
        // separate from the session chip. Crash history and session history are different screens
        // reached from different places (FR-038a, FR-027d).
        crashButton.setImage(OverlayGlyph.history.image(size: CGSize(width: 14, height: 14)), for: .normal)
        crashButton.accessibilityLabel = "Crash history"
        crashButton.addTarget(self, action: #selector(handleCrashTap), for: .touchUpInside)

        closeButton.setImage(OverlayGlyph.close.image(size: CGSize(width: 14, height: 14)), for: .normal)
        closeButton.addTarget(self, action: #selector(handleCloseTap), for: .touchUpInside)
        closeButton.accessibilityLabel = "Close Test Lab"

        for button in headerButtons {
            button.layer.cornerRadius = OverlayTheme.Radius.medium
            button.layer.borderWidth = 1
        }

        // FR-027b: connection status with a one-tap path to pair or disconnect.
        connectionRow.layer.cornerRadius = OverlayTheme.Radius.medium
        connectionRow.layer.borderWidth = 1
        connectionRow.addTarget(self, action: #selector(handleConnectionTap), for: .touchUpInside)
        connectionDot.layer.cornerRadius = 3.5
        connectionLabel.font = .overlay(ofSize: 11, weight: .medium)
        connectionRow.addSubview(connectionDot)
        connectionRow.addSubview(connectionLabel)
        // The collapsing rows slide up *under* the brand row rather than shrinking, so nothing
        // reflows — and the clip is what makes that invisible instead of rows drawn over the
        // buttons (ios-090).
        header.clipsToBounds = true
        header.addSubview(connectionRow)
        header.addSubview(deviceIdRow)

        header.addSubview(brandMark)
        header.addSubview(brandName)
        header.addSubview(brandVersion)
        headerButtons.forEach(header.addSubview)
        sessionDot.layer.cornerRadius = 3
        sessionLabel.font = UIFont.overlayMono(ofSize: 11, weight: .medium)
        sessionChip.accessibilityLabel = "Session history"
        sessionChip.layer.cornerRadius = OverlayTheme.Radius.small
        sessionChip.addTarget(self, action: #selector(handleSessionTap), for: .touchUpInside)
        sessionChip.addSubview(sessionDot)
        sessionChip.addSubview(sessionLabel)
        header.addSubview(sessionChip)

        addSubview(header)
        addSubview(separator)
        addSubview(pausedBanner)
        addSubview(readOnlyBanner)
        addSubview(testBanner)
        addSubview(content)

        // All three banners take their height out of the content area, so all three have to mark
        // the sheet dirty when they change — the test banner when it resizes, the other two when
        // they appear or disappear.
        testBanner.onHeightChange = { [weak self] in self?.setNeedsLayout() }
        readOnlyBanner.onVisibilityChange = { [weak self] in self?.setNeedsLayout() }
        pausedBanner.onVisibilityChange = { [weak self] in self?.setNeedsLayout() }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        addGestureRecognizer(pan)
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.background.uiColor
        layer.borderColor = theme.borderHigh.uiColor.cgColor
        handle.backgroundColor = theme.borderHigh.uiColor
        header.backgroundColor = theme.surface.uiColor
        separator.backgroundColor = theme.border.uiColor
        // Untinted and untiled in both themes: a brand mark that changes colour with the theme
        // is not a brand mark, and Android's does not either.
        brandMark.backgroundColor = .clear
        brandName.textColor = theme.foreground.uiColor
        brandVersion.textColor = theme.muted.uiColor
        content.backgroundColor = theme.background.uiColor

        refreshThemeButton()

        for button in headerButtons {
            button.backgroundColor = theme.surfaceRaised.uiColor
            button.layer.borderColor = theme.border.uiColor.cgColor
            button.tintColor = theme.muted.uiColor
        }
        connectionRow.backgroundColor = theme.surfaceRaised.uiColor
        connectionRow.layer.borderColor = theme.border.uiColor.cgColor
        connectionLabel.textColor = theme.foreground.uiColor
        deviceIdRow.apply(theme: theme)
        // `surfaceRaised`, not `surface`: the header is already `surface`, so a chip painted the
        // same colour is invisible as a control — found in a render.
        sessionChip.backgroundColor = theme.surfaceRaised.uiColor
        sessionLabel.textColor = theme.muted.uiColor
        sessionDot.backgroundColor = theme.success.uiColor
        testBanner.apply(theme: theme)
        readOnlyBanner.apply(theme: theme)
        pausedBanner.apply(theme: theme)
        applyConnectionState(connectionState)
    }

    // MARK: - Connection row (FR-027b)

    private var connectionState: TransportState = .idle

    /// Shows what the transport is actually doing, and what tapping will do about it. A row that
    /// only ever said "not connected" would be the inert affordance FR-050b forbids.
    func applyConnectionState(_ state: TransportState) {
        connectionState = state
        // The sheet is built before `TestlabSDK.start` in some orders, so the row's first read can be
        // of a device id that does not exist yet. Re-read here rather than caching at init — the
        // same class of bug as a screen that renders once and never again.
        deviceIdRow.refresh()
        let colour: OverlayColor
        var isBlinking = false
        switch state {
        case .idle:
            connectionLabel.text = "Not connected · Scan QR"
            colour = theme.muted
        case .connecting, .handshaking:
            connectionLabel.text = "Connecting…"
            colour = theme.warn
            isBlinking = true
        case .paired:
            connectionLabel.text = "Connected · Tap to disconnect"
            // `.conn-dot.connected { background: var(--accent) }` — not the semantic success
            // token (ios-dp-011).
            colour = theme.accent
        case .reconnecting(let attempt):
            connectionLabel.text = "Reconnecting… (attempt \(attempt + 1))"
            colour = theme.warn
            isBlinking = true
        case .refused(let reason):
            // The reason is shown, not swallowed: "not connected" for a version mismatch sends
            // the tester looking at their Wi-Fi.
            connectionLabel.text = reason
            colour = theme.danger
        }
        connectionDot.backgroundColor = colour.uiColor
        // `.conn-dot.connecting { animation: blink 1s ease-in-out infinite }`.
        connectionDot.layer.removeAnimation(forKey: "blink")
        if isBlinking {
            let blink = CABasicAnimation(keyPath: "opacity")
            blink.fromValue = 1.0
            blink.toValue = 0.3
            blink.duration = 1
            blink.autoreverses = true
            blink.repeatCount = .infinity
            blink.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            connectionDot.layer.add(blink, forKey: "blink")
        } else {
            connectionDot.layer.opacity = 1
        }
        connectionLabel.numberOfLines = 2
        setNeedsLayout()
    }

    @objc private func handleConnectionTap() {
        onConnectionTapped?(connectionState)
    }

    // MARK: - Session chip (FR-027d)

    /// Names the session on screen — the live one, or the archive being replayed. The dot goes
    /// amber in an archive, because the chip is the one piece of chrome that is *about* which
    /// session you are in.
    func applySession(name: String, isLive: Bool) {
        sessionLabel.text = name
        sessionDot.backgroundColor = (isLive ? theme.success : theme.warn).uiColor
        setNeedsLayout()
    }

    @objc private func handleSessionTap() { onSessionTapped?() }

    /// The design dims and disables the connection row in read-only mode. Pairing is about the
    /// live session, so offering it over an archive would act on something that is not on screen.
    func setConnectionEnabled(_ enabled: Bool) {
        connectionRow.isEnabled = enabled
        connectionRow.alpha = enabled ? 1 : 0.5
    }

    var connectionIsEnabledForTesting: Bool { connectionRow.isEnabled }

    /// Tapping the row: pair when idle or refused, disconnect when paired.
    var onConnectionTapped: ((TransportState) -> Void)?

    // MARK: - Layout

    /// The header's height, so the controller can size the sheet's content area.
    /// Brand row, then the design's session strip, then the connection row, then the device ID.
    ///
    /// The device ID costs the content area 34 pt (ios-039). Taken rather than floated over the
    /// list, for the reason the banners are: an inspector partly hidden behind something silently
    /// loses rows off the bottom.
    static let headerHeight: CGFloat = 154

    /// Where the collapsible part of the header starts — the session strip's own `y` (ios-090).
    ///
    /// Above it sit the brand row and the six controls, which **never** collapse: they are how a
    /// tester closes the sheet, files a bug or opens the library, and a control that scrolls away
    /// is a control that is not there. Below it are the three rows Android also collapses —
    /// session chip, connection row, device ID — which *describe* state rather than offering an
    /// action on it.
    static let collapsibleTop: CGFloat = 54

    /// How much height the header can give back to the list: everything from the session strip
    /// to the bottom of the device ID row.
    static let collapsibleHeight: CGFloat = headerHeight - collapsibleTop

    /// 0 = the full 154 pt header; 1 = only the brand row and its controls.
    ///
    /// Read in `layoutSubviews`, driven by the inspector list's scroll offset — see
    /// `setHeaderCollapse(_:)`.
    private(set) var headerCollapseFraction: CGFloat = 0

    /// Collapses the header as the list scrolls up, and restores it as the list comes back.
    ///
    /// **A pure function of the list's offset**, not an accumulated gesture state. Android tracks
    /// its own `headerCollapseOffsetPx` across a nested-scroll chain because its sheet expansion,
    /// header collapse and list scroll all compete for the same drag; iOS's sheet drag is a
    /// separate gesture on the handle, so there is nothing to arbitrate, and an offset the list
    /// already owns cannot drift out of step with it the way a second copy would.
    ///
    /// Returns whether anything changed, so a scroll inside the list that moves nothing does not
    /// schedule a layout pass on every frame.
    @discardableResult
    func setHeaderCollapse(_ fraction: CGFloat) -> Bool {
        let clamped = min(max(fraction, 0), 1)
        guard abs(clamped - headerCollapseFraction) > 0.0001 else { return false }
        headerCollapseFraction = clamped
        setNeedsLayout()
        layoutIfNeeded()
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        handle.frame = CGRect(x: (bounds.width - 36) / 2, y: 8, width: 36, height: 5)

        let topInset: CGFloat = 20
        // The height the header has given back to the list (ios-090). Everything below the header
        // already follows `header.frame.maxY`, so the content area grows by exactly this much.
        let collapsed = (Self.collapsibleHeight * headerCollapseFraction).rounded()
        header.frame = CGRect(
            x: 0, y: topInset, width: bounds.width, height: Self.headerHeight - collapsed
        )

        let side: CGFloat = 20
        brandMark.frame = CGRect(x: side, y: 17, width: 30, height: 30)
        // Fills the container — the 7 pt inset existed to leave the accent tile a border around
        // a 16 pt glyph, and there is no tile behind it any more.
        brandGlyph.frame = brandMark.bounds

        // The controls shrink below 360 pt (the iOS 13 floor still has 320 pt phones), and the
        // brand block is measured from whatever room is left. Six buttons needed that at ios-080;
        // four since ios-150 leave the version line room even at 320 pt.
        let isNarrow = bounds.width < 360
        let buttonSize: CGFloat = isNarrow ? 27 : 30
        let buttonGap: CGFloat = isNarrow ? 4 : 6
        let buttonY = 17 + (30 - buttonSize) / 2
        var buttonX = bounds.width - side - buttonSize
        for button in headerButtons.reversed() {
            button.frame = CGRect(x: buttonX, y: buttonY, width: buttonSize, height: buttonSize)
            buttonX -= buttonSize + buttonGap
        }

        let brandX = side + 38
        let brandWidth = max(0, (headerButtons.first?.frame.minX ?? bounds.width) - 8 - brandX)
        brandName.frame = CGRect(x: brandX, y: 16, width: brandWidth, height: 18)
        brandVersion.frame = CGRect(x: brandX, y: 34, width: brandWidth, height: 12)
        // The version line yields before the name does: it is the least load-bearing thing in the
        // header, and a truncated "SDK v1…" says less than nothing.
        brandVersion.isHidden = brandWidth < 60

        // The design's session strip, between the brand row and the connection row.
        let chipWidth = min(
            bounds.width - side * 2,
            ceil(sessionLabel.sizeThatFits(CGSize(width: bounds.width, height: 20)).width) + 30
        )
        sessionChip.frame = CGRect(
            x: side, y: Self.collapsibleTop - collapsed, width: chipWidth, height: 22
        )
        sessionDot.frame = CGRect(x: 9, y: 8, width: 6, height: 6)
        sessionLabel.frame = CGRect(
            x: 21, y: 0, width: max(0, chipWidth - 29), height: 22
        )

        connectionRow.frame = CGRect(
            x: side, y: 82 - collapsed, width: bounds.width - side * 2, height: 30
        )
        connectionDot.frame = CGRect(x: 10.5, y: 11.5, width: 7, height: 7)
        connectionLabel.frame = CGRect(
            x: 26, y: 0, width: connectionRow.bounds.width - 36, height: 30
        )

        deviceIdRow.frame = CGRect(
            x: side, y: connectionRow.frame.maxY + 6,
            width: bounds.width - side * 2, height: DeviceIdRow.height
        )

        // Faded faster than it moves (Android's 1.2×), so the rows are gone before they reach the
        // brand row rather than sliding visibly underneath it.
        let collapsingAlpha = min(max(1 - headerCollapseFraction * 1.2, 0), 1)
        sessionChip.alpha = collapsingAlpha
        connectionRow.alpha = collapsingAlpha
        deviceIdRow.alpha = collapsingAlpha

        // **They stop taking touches the moment they start moving.** `sessionChip` is added last,
        // so it sits above the brand row and the six controls; sliding a half-faded chip over the
        // close button while it still accepts taps would swallow them, and the tester would read
        // it as the button being broken. Fading alone does not prevent that — only alpha 0 does,
        // and that is the very end of the travel.
        let isAtRest = headerCollapseFraction == 0
        sessionChip.isUserInteractionEnabled = isAtRest
        connectionRow.isUserInteractionEnabled = isAtRest
        deviceIdRow.isUserInteractionEnabled = isAtRest

        separator.frame = CGRect(
            x: 0, y: header.frame.maxY, width: bounds.width, height: 1 / UIScreen.main.scale
        )

        // The banners take their height *out of* the content area rather than floating over it —
        // an inspector partly hidden behind one would silently lose rows.
        var contentTop = separator.frame.maxY
        if !pausedBanner.isHidden {
            pausedBanner.frame = CGRect(
                x: 0, y: contentTop, width: bounds.width, height: CapturePausedBanner.height
            )
            contentTop = pausedBanner.frame.maxY
        }
        if !readOnlyBanner.isHidden {
            // Full-bleed, unlike the inset test banner: FR-027d wants read-only mode *clearly*
            // indicated, and a strip that spans the sheet is harder to read past than a card.
            readOnlyBanner.frame = CGRect(
                x: 0, y: contentTop, width: bounds.width, height: ReadOnlyBanner.height
            )
            contentTop = readOnlyBanner.frame.maxY
        }
        if !testBanner.isHidden {
            let bannerWidth = bounds.width - side * 2
            testBanner.frame = CGRect(
                x: side, y: contentTop + 10, width: bannerWidth,
                height: testBanner.height(forWidth: bannerWidth)
            )
            contentTop = testBanner.frame.maxY + 10
        }

        content.frame = CGRect(
            x: 0, y: contentTop,
            width: bounds.width, height: max(0, bounds.height - contentTop)
        )
    }

    // MARK: - Detents

    /// Moves to a detent. The controller owns the frame; this only records intent and squares the
    /// corners at full screen, matching the design's `border-radius: 0` when expanded.
    func setDetent(_ detent: OverlaySheetDetent) {
        self.detent = detent
        layer.cornerRadius = detent == .expanded ? 0 : OverlayTheme.Radius.extraLarge
        handle.alpha = detent == .expanded ? 0 : 1
    }

    // MARK: - Interaction

    @objc private func handleCloseTap() {
        onDismissed?()
    }

    @objc private func handleThemeTap() {
        onThemeToggle?()
    }

    @objc private func handleLibraryTap() {
        onOpenCaptureLibrary?()
    }

    @objc private func handleCrashTap() {
        onOpenCrashHistory?()
    }

    /// FR-043 — the on-device capture library.
    var onOpenCaptureLibrary: (() -> Void)?
    /// FR-038a — browsable crash history.
    var onOpenCrashHistory: (() -> Void)?

    /// Left to right, in the order they are laid out. One list, so adding a control cannot style
    /// it in one place and lay it out in another. Android's order (`DashboardSheetHeader`): theme,
    /// library, crash history, close (ios-150).
    private var headerButtons: [UIButton] {
        [themeButton, libraryButton, crashButton, closeButton]
    }

    /// Drag to change detent. Resolution lives in `OverlaySheetDetent.resolve` so the rule is
    /// testable without staging a gesture.
    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let container = superview else { return }
        let translation = recognizer.translation(in: container).y

        switch recognizer.state {
        case .began:
            dragStartDetent = detent

        case .changed:
            // Follows the finger, but only downward past the current detent — dragging up beyond
            // full screen would leave a gap under the sheet.
            let resistance: CGFloat = translation < 0 ? 0.25 : 1
            onDragged?(translation * resistance)

        case .ended, .cancelled, .failed:
            let resolved = OverlaySheetDetent.resolve(
                from: dragStartDetent, translation: translation, sheetHeight: bounds.height
            )
            onDragEnded?(resolved)

        default:
            break
        }
    }

    /// Live drag offset, in points from the resting position.
    var onDragged: ((CGFloat) -> Void)?
    /// The detent the drag resolved to.
    var onDragEnded: ((OverlaySheetDetent) -> Void)?

    // MARK: - Test seams

    func simulateCloseTapForTesting() { Self.invokeTouchUpInside(on: closeButton) }
    func simulateThemeTapForTesting() { Self.invokeTouchUpInside(on: themeButton) }
    func simulateLibraryTapForTesting() { Self.invokeTouchUpInside(on: libraryButton) }
    func simulateCrashHistoryTapForTesting() { Self.invokeTouchUpInside(on: crashButton) }
    /// Header geometry, for the narrow-width layout check — nothing may run off the edge or under
    /// the brand block.
    var headerButtonFramesForTesting: [CGRect] { headerButtons.map(\.frame) }
    var headerButtonLabelsForTesting: [String?] { headerButtons.map(\.accessibilityLabel) }
    var libraryButtonImageForTesting: UIImage? { libraryButton.image(for: .normal) }
    var brandNameFrameForTesting: CGRect { brandName.frame }
    var isBrandVersionVisibleForTesting: Bool { !brandVersion.isHidden }
    var brandNameForTesting: String? { brandName.text }
    var brandGlyphImageForTesting: UIImage? { brandGlyph.image }
    var brandGlyphFrameForTesting: CGRect { brandGlyph.frame }
    var brandMarkBoundsForTesting: CGRect { brandMark.bounds }
    /// Clear once the mark draws its own tile (ios-043) — an accent square behind it would be a
    /// second tile showing at the corners the brand asset rounds off.
    var brandMarkBackgroundForTesting: UIColor? { brandMark.backgroundColor }
    var brandVersionIsHiddenForTesting: Bool { brandVersion.isHidden }
    func simulateConnectionTapForTesting() { handleConnectionTap() }
    var connectionTextForTesting: String? { connectionLabel.text }
    var deviceIdRowForTesting: DeviceIdRow { deviceIdRow }
    var connectionRowFrameForTesting: CGRect { connectionRow.frame }
    var headerBottomForTesting: CGFloat { header.frame.maxY }
    /// ios-090 — the header's live height, and whether the collapsing rows still take touches.
    var headerHeightForTesting: CGFloat { header.frame.height }
    var sessionChipFrameForTesting: CGRect { sessionChip.frame }
    var areCollapsingRowsInteractiveForTesting: Bool {
        sessionChip.isUserInteractionEnabled
            && connectionRow.isUserInteractionEnabled
            && deviceIdRow.isUserInteractionEnabled
    }
    /// Through the chip's own target table, so an unwired chip fails the test.
    func simulateSessionTapForTesting() {
        OverlaySheetView.invokeTouchUpInsideForTesting(on: sessionChip)
    }
    var sessionTextForTesting: String? { sessionLabel.text }

    /// Invokes whatever a control has actually registered for `.touchUpInside`.
    ///
    /// **Not `sendActions(for:)`** — measured: in a test bundle with no app host it silently does
    /// nothing, because it dispatches through `UIApplication.sendAction` and there is no
    /// responder chain to walk. A test built on it passes whether or not the button is wired,
    /// which is the worst thing a test can do.
    ///
    /// Reading the control's own target/action table keeps the assertion honest: an unwired
    /// button has an empty table, so nothing runs and the test fails.
    static func invokeTouchUpInsideForTesting(on control: UIControl) {
        invokeTouchUpInside(on: control)
    }

    private static func invokeTouchUpInside(on control: UIControl) {
        for target in control.allTargets {
            let actions = control.actions(forTarget: target, forControlEvent: .touchUpInside) ?? []
            for action in actions {
                (target as AnyObject).perform(Selector(action), with: control)
            }
        }
    }
}

#endif

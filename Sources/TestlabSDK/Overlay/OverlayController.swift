import Foundation

#if canImport(UIKit)
import UIKit
import PhotosUI
import AVKit
#endif

/// Owns the overlay: its window, its floating button and its sheet (FR-027, FR-027a, FR-027e,
/// FR-027f).
///
/// Installed from `TestlabSDKCore.start` **only when `config.mode == .overlay`**. In `headless` mode
/// nothing here runs and no window is created — capture and streaming are unaffected (FR-027).
enum OverlayController {

    private static let lock = NSLock()
    private static var isInstalled = false

    static var isPresenting: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isInstalled
    }

    /// Idempotent, like every other install in the SDK.
    static func install() {
        lock.lock()
        guard !isInstalled else {
            lock.unlock()
            return
        }
        isInstalled = true
        lock.unlock()

        #if canImport(UIKit)
        OverlayPresenter.shared.attach()
        #endif
    }

    static func uninstall() {
        lock.lock()
        guard isInstalled else {
            lock.unlock()
            return
        }
        isInstalled = false
        lock.unlock()

        // Handed back rather than left pointing at a torn-down controller: the closures are
        // `[weak self]`, so a stale one would not crash — it would silently swallow a pushed test
        // case that should have been stashed as pending instead.
        PairingCoordinator.shared.onTestCasePush = nil
        PairingCoordinator.shared.onActiveTestCaseChange = nil
        // Same reasoning: a stale handler would not crash, it would quietly update a banner in a
        // torn-down sheet while the live one said capture was running.
        TestlabSDKCore.shared.captureGate.onChange = nil

        #if canImport(UIKit)
        OverlayPresenter.shared.detach()
        #endif
    }
}

#if canImport(UIKit)

/// The UIKit half. A singleton because the window it owns must outlive any one call and there is
/// exactly one overlay per process — the same shape `StandardErrorCapture` uses.
final class OverlayPresenter {

    static let shared = OverlayPresenter()

    private var window: OverlayWindow?
    private var root: OverlayRootViewController?
    private var sceneObserver: NSObjectProtocol?

    private init() {}

    /// Builds the window, on the main thread, once a host window exists to sit above.
    ///
    /// **Deferred to the next run-loop turn on purpose.** `TestlabSDK.start` is called from
    /// `didFinishLaunchingWithOptions`, which for a scene-based host runs *before* any
    /// `UIWindowScene` exists — there would be nothing to attach to. By the next turn the host
    /// has made its own window key, which is also what keeps us from stealing key status.
    func attach() {
        onMain { [weak self] in
            guard let self = self, self.window == nil else { return }
            if !self.buildWindow() {
                // No scene yet. Wait for one rather than falling back to `UIScreen.main`, which
                // on a scene-based host produces a window that never appears.
                self.observeSceneActivation()
            }
        }
    }

    func detach() {
        onMain { [weak self] in
            guard let self = self else { return }
            if let observer = self.sceneObserver {
                NotificationCenter.default.removeObserver(observer)
                self.sceneObserver = nil
            }
            self.root?.tearDown()
            self.window?.isHidden = true
            self.window?.rootViewController = nil
            self.window = nil
            self.root = nil
        }
    }

    /// - Returns: whether a window was created.
    @discardableResult
    private func buildWindow() -> Bool {
        let created: OverlayWindow
        if let scene = Self.activeWindowScene() {
            created = OverlayWindow(windowScene: scene)
            created.frame = scene.coordinateSpace.bounds
        } else if Self.hostUsesScenes {
            return false
        } else {
            created = OverlayWindow(frame: UIScreen.main.bounds)
        }

        let controller = OverlayRootViewController()
        created.rootViewController = controller
        // `isHidden`, never `makeKeyAndVisible()` — see `OverlayWindow`. Taking key status from
        // the host would break its keyboard and first-responder chain.
        created.isHidden = false
        // `viewDidLoad` pinned the style too, but the view had no window then, so the pin never
        // landed: the overlay window stayed unpinned in every theme. Found by ios-133's test
        // asserting it. The window is the controller's only once it is shown.
        controller.syncThemeWithWindow()

        window = created
        root = controller
        return true
    }

    private func observeSceneActivation() {
        guard sceneObserver == nil else { return }
        sceneObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self, self.window == nil else { return }
            if self.buildWindow(), let observer = self.sceneObserver {
                NotificationCenter.default.removeObserver(observer)
                self.sceneObserver = nil
            }
        }
    }

    /// Whether the host opted into the scene lifecycle. Read from the Info.plist rather than
    /// inferred from `connectedScenes`, which is legitimately empty for a moment during launch —
    /// and treating that moment as "not scene-based" builds a window on the wrong screen.
    private static var hostUsesScenes: Bool {
        Bundle.main.infoDictionary?["UIApplicationSceneManifest"] != nil
    }

    private static func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    /// UIKit only. Callers reach this from `TestlabSDK.start`, which a host may legitimately call off
    /// the main thread.
    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            // Still async: `attach` is called from inside `start`, and building a window
            // synchronously there is what the deferral above exists to avoid.
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    // Test seams.
    var installedWindow: OverlayWindow? { window }
    var rootController: OverlayRootViewController? { root }
}

/// The overlay's root view controller — the FAB, the backdrop and the sheet, over a passthrough
/// background.
final class OverlayRootViewController: UIViewController {

    /// The tester's choice, else the host's `config.themeMode` (ios-133).
    private(set) var themeMode: TestlabSDKThemeMode = OverlayThemeStore.mode(
        config: TestlabSDKCore.shared.activeConfig?.themeMode
    )
    /// Before the view has a window, what the screen says; `system` is re-read once it has one.
    private(set) lazy var theme: OverlayTheme = OverlayTheme.theme(for: OverlayThemeStore.appearance(
        for: themeMode, systemIsDark: UIScreen.main.traitCollection.userInterfaceStyle == .dark
    ))
    private var floatingButton: OverlayFloatingButton!
    private var sheet: OverlaySheetView!
    private var inspector: InspectorView!
    private let backdrop = UIView()
    private var dragOffset: CGFloat = 0

    /// The sort/filter sheet and the clear confirmation, when presented. Both live in the
    /// overlay's **own** window — presenting a `UIViewController` or a `UIAlertController` would
    /// need a host view controller to present from, which is what R17's separate window avoids.
    private var sortFilterSheet: InspectorSortFilterSheet?
    private var clearConfirmation: ConfirmationPopupView?
    /// Up while the tester is being asked whether they meant to throw a report away (ios-098).
    private var discardConfirmation: ConfirmationPopupView?
    /// The FAB's speed dial (ios-100), while open.
    private var speedDial: FABSpeedDial?
    /// The manual recording's clock (ios-082): the FAB's `mm:ss` and the limit check (FR-045a).
    private var recordingTimer: Timer?
    /// The report's `+ Add` sources (ios-106), while open.
    private var evidenceSources: EvidenceSourceTray?
    private var recordDetail: RecordDetailView?
    private var captureLibrary: CaptureLibraryView?
    private var pairing: PairingView?
    /// A code was accepted in the open pairing sheet and the connection is not settled yet
    /// (ios-116). While true, closing the sheet asks first and the transport's state drives it.
    /// The crash video's player while it is up (ios-125). Weak: dismissing it is the system's.
    private weak var videoPlayer: AVPlayerViewController?
    /// What the last share sheet was handed: a test cannot rely on the presentation itself.
    private var lastSharedItems: [Any]?
    private var isPairingAttempt = false
    private var cancelPairingConfirmation: ConfirmationPopupView?
    private var disconnectConfirmation: ConfirmationPopupView?
    private var testCasePrompt: TestCasePromptView?
    private var sessionHistory: SessionHistorySheet?
    private var sessionRename: SessionRenamePrompt?
    private var crashHistory: CrashHistoryView?
    private var crashTray: CrashTray?
    private var crashReport: CrashReportView?
    private var toast: ToastView?
    private var bugReport: BugReportView?

    override func loadView() {
        // Passthrough, so a tap on the host app behind the overlay reaches the host.
        view = OverlayPassthroughView()
        view.backgroundColor = .clear
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        backdrop.alpha = 0
        backdrop.isHidden = true
        backdrop.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handleBackdropTap))
        )
        view.addSubview(backdrop)

        sheet = OverlaySheetView(theme: theme)
        sheet.themeMode = themeMode
        sheet.isHidden = true
        sheet.onDismissed = { [weak self] in self?.close() }
        sheet.onThemeToggle = { [weak self] in self?.toggleTheme() }
        // Android's words (ios-144).
        sheet.onDeviceIdCopied = { [weak self] in
            self?.showToast("Device ID copied to clipboard")
        }
        sheet.onConnectionTapped = { [weak self] state in self?.handleConnection(state) }
        // The row must reflect the transport, not a guess — including a reconnect the tester did
        // not initiate (FR-026).
        // A crash screen already open when its video finishes compiling shows it then (ios-125).
        Dashcam.onRecordingsCompiled = { [weak self] _ in
            DispatchQueue.main.async {
                self?.crashTray?.refreshRecording()
                self?.crashReport?.refreshRecording()
            }
        }
        // The report's test plan card mirrors the desktop's runner (ios-128).
        PairingCoordinator.shared.onRunnerStateChange = { [weak self] _ in
            DispatchQueue.main.async { self?.refreshBugReportRunner() }
        }
        // A rename from the desktop (ios-185) redraws what names the session.
        PairingCoordinator.shared.onSessionRenamed = { [weak self] sessionId in
            self?.sessionWasRenamedElsewhere(sessionId)
        }
        PairingCoordinator.shared.onStateChange = { [weak self] state in
            DispatchQueue.main.async {
                self?.sheet?.applyConnectionState(state)
                self?.followPairingAttempt(state)
                self?.refreshBugReportRunner()
                // The crash report screen's sync button (ios-037) has no subscription of its
                // own — one `onStateChange` slot on the coordinator, already spoken for by the
                // connection row, so this is the same pattern `pausedBanner` and `floatingButton`
                // already use to piggyback on it.
                self?.crashReport?.refreshSyncState()
                self?.crashTray?.refreshSyncState()
            }
        }
        sheet.applyConnectionState(PairingCoordinator.shared.state)

        // Test cases (FR-012a, FR-012b). Read *and* subscribed, for the same reason the connection
        // state is: this runs a turn after `start`, and a push can land in the gap.
        PairingCoordinator.shared.onTestCasePush = { [weak self] testCase in
            DispatchQueue.main.async { self?.presentTestCasePrompt(for: testCase) }
        }
        PairingCoordinator.shared.onActiveTestCaseChange = { [weak self] testCase in
            DispatchQueue.main.async { self?.sheet.testBanner.show(testCase) }
        }
        sheet.testBanner.show(PairingCoordinator.shared.activeTestCase)
        if let pending = PairingCoordinator.shared.takePendingTestCase() {
            presentTestCasePrompt(for: pending)
        }
        sheet.onOpenCaptureLibrary = { [weak self] in self?.presentCaptureLibrary() }
        sheet.onOpenCrashHistory = { [weak self] in self?.presentCrashHistory() }
        sheet.onSessionTapped = { [weak self] in self?.presentSessionHistory() }
        sheet.readOnlyBanner.onExit = { [weak self] in self?.exitReadOnly() }

        // Paused capture must be visible (FR-050b), and the pause may have come from the desktop
        // rather than from anyone holding the device. Read *and* subscribed, like the connection
        // state and for the same reason: this runs a turn after `start`, and a `command` frame can
        // land in the gap.
        sheet.pausedBanner.show(paused: TestlabSDKCore.shared.captureGate.isPaused)
        TestlabSDKCore.shared.captureGate.onChange = { [weak self] paused in
            DispatchQueue.main.async {
                self?.sheet.pausedBanner.show(paused: paused)
                self?.floatingButton.setPaused(paused)
                self?.view.setNeedsLayout()
            }
        }
        sheet.pausedBanner.onResume = { TestlabSDK.resumeCapture() }
        refreshSessionChip()
        sheet.onDragged = { [weak self] offset in self?.applyDragOffset(offset) }
        sheet.onDragEnded = { [weak self] detent in self?.settle(to: detent) }
        view.addSubview(sheet)

        inspector = InspectorView(theme: theme)
        inspector.onPresentSortFilter = { [weak self] in self?.presentSortFilter(for: $0) }
        inspector.onPresentGroupMode = { [weak self] in self?.presentGroupMode(for: $0) }
        inspector.onPresentClearConfirmation = { [weak self] in self?.presentClearConfirmation(for: $0) }
        inspector.onShareList = { [weak self] text in self?.presentShareSheet(for: text) }
        inspector.onNothingToShare = { [weak self] in self?.showToast("Nothing to share yet") }
        inspector.onOpenDetail = { [weak self] subject, action in
            self?.presentDetail(for: subject, action: action)
        }
        // The list's scroll gives the header's lower half back to the list (ios-090). The
        // inspector reports a distance and the sheet decides what it means, so neither knows the
        // other's geometry — and the sheet's own drag gesture stays the only thing that moves the
        // sheet itself.
        inspector.onScroll = { [weak self] distanceFromTop in
            guard let self = self else { return }
            self.sheet.setHeaderCollapse(distanceFromTop / OverlaySheetView.collapsibleHeight)
            // The inspector fills the content area, which just changed height.
            self.inspector.frame = self.sheet.content.bounds
        }
        sheet.content.addSubview(inspector)

        floatingButton = OverlayFloatingButton(theme: theme)
        // Android's model since `b605817` (ios-100, the 2026-09-23 Decision): tap → the speed dial,
        // hold → pause/resume. The screenshot and the dashboard are the dial's items now.
        // While recording, a tap on the FAB stops it, as on Android: the red FAB with its clock is
        // the recording, and stopping it should not take two taps through the dial.
        floatingButton.onTap = { [weak self] in
            guard let self = self else { return }
            if ManualRecording.shared.isRecording {
                self.stopManualRecording()
            } else {
                self.toggleSpeedDial()
            }
        }
        followRecording()
        floatingButton.onLongPress = { [weak self] in self?.toggleCapturePauseFromFAB() }
        floatingButton.onDragBegan = { [weak self] in self?.closeSpeedDial() }
        floatingButton.setPaused(TestlabSDKCore.shared.captureGate.isPaused)
        view.addSubview(floatingButton)

        applyThemeToWindow()
        presentCrashTrayIfACrashIsWaiting()

        // A session the SDK could not archive is a thing the tester loses without being told
        // otherwise (ios-058). The toast is the same one every other background-time event uses.
        SessionArchiver.onArchiveRefused = { [weak self] in
            DispatchQueue.main.async {
                // The configured cap (ios-059), not the default: a toast naming 20 on a host that
                // set 5 sends the tester looking for fifteen sessions that were never allowed.
                let cap = TestlabSDKCore.shared.deviceStore?.sessions.maxSessions
                    ?? TestlabSDKConfig.defaultMaxSessions
                self?.showToast(
                    "Session history is full (\(cap)). Delete one to keep archiving."
                )
            }
        }
    }

    // MARK: - A crash that is waiting (ios-053)

    /// `UserDefaults`, keyed like every other overlay preference. It has to be *persisted*: the
    /// point is the launch **after** the crash, so anything held in memory is by definition gone
    /// by the time the answer is needed.
    static let lastSeenCrashDefaultsKey = "com.testlabsdk.overlay.lastSeenCrashId"

    /// Opens the newest crash the tester has not been shown yet — once, as a tray.
    ///
    /// **Not keyed on "was a crash promoted this launch".** That is the obvious rule and it only
    /// covers half the crashes: the signal path writes a `PendingCrash` and promotes it next
    /// launch, but an uncaught `NSException` is recorded straight into `CrashHistory` by the dying
    /// process, so nothing is promoted for it and it would never open. "Newest crash this device
    /// has not seen" covers both paths with one rule.
    ///
    /// Marked seen when it is **shown**, not when it is dismissed. A tester who force-quits
    /// instead of dismissing has still seen it; making dismissal the trigger would reopen the same
    /// crash on every launch until they cooperated.
    private func presentCrashTrayIfACrashIsWaiting() {
        guard crashTray == nil, recordDetail == nil, crashReport == nil else { return }
        guard let crash = TestlabSDKCore.shared.deviceStore?.crashes.all.first else { return }

        let defaults = UserDefaults.standard
        let seen = defaults.string(forKey: Self.lastSeenCrashDefaultsKey)
        guard seen != crash.crashId.uuidString else { return }
        defaults.set(crash.crashId.uuidString, forKey: Self.lastSeenCrashDefaultsKey)

        presentCrashTray(for: crash)
    }

    private func presentCrashTray(for crash: CrashReport) {
        guard crashTray == nil else { return }
        let tray = CrashTray(crash: crash, theme: theme)
        tray.onClose = { [weak self] in self?.dismissCrashTray() }
        tray.onOpenDetail = { [weak self] subject, action in
            self?.presentDetail(for: subject, action: action)
        }
        tray.onSynced = { [weak self] in self?.showToast("Crash synced to desktop") }
        tray.onReportBug = { [weak self] crash in self?.reportBug(from: crash) }
        tray.onRequestPairing = { [weak self] in self?.presentPairing() }
        tray.onShare = { [weak self] text in self?.presentShareSheet(for: text) }
        tray.onPlayRecording = { [weak self] url in self?.presentVideoPlayer(for: url) }
        tray.frame = view.bounds
        view.addSubview(tray)
        crashTray = tray
    }

    private func dismissCrashTray() {
        crashTray?.removeFromSuperview()
        crashTray = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        backdrop.frame = view.bounds
        // `layoutSheet` sizes the sheet and, after forcing its layout pass, the inspector inside
        // it — so it must come first. Setting the inspector's frame here would use a stale
        // `content.bounds`.
        layoutSheet(animated: false)
        sortFilterSheet?.frame = view.bounds
        clearConfirmation?.frame = view.bounds
        discardConfirmation?.frame = view.bounds
        recordDetail?.frame = view.bounds
        captureLibrary?.frame = view.bounds
        crashTray?.frame = view.bounds
        pairing?.frame = view.bounds
        cancelPairingConfirmation?.frame = view.bounds
        testCasePrompt?.frame = view.bounds
        sessionHistory?.frame = view.bounds
        sessionRename?.frame = view.bounds
        crashHistory?.frame = view.bounds
        crashReport?.frame = view.bounds
        toast?.frame = view.bounds
        floatingButton.layout(
            in: view.bounds, safeArea: OverlayInsets(view.safeAreaInsets), animated: false
        )
        if let dial = speedDial {
            dial.frame = view.bounds
            dial.layout(around: floatingButton.frame, in: view.bounds)
        }
    }

    func tearDown() {
        inspector.stopRefreshing()
    }

    // MARK: - Presentation

    private(set) var detent: OverlaySheetDetent = .dismissed

    func open() {
        guard detent == .dismissed else { return }
        setDetent(.partial, animated: true)
    }

    func close() {
        guard detent != .dismissed else { return }
        setDetent(.dismissed, animated: true)
    }

    private func settle(to resolved: OverlaySheetDetent) {
        dragOffset = 0
        setDetent(resolved, animated: true)
    }

    private func setDetent(_ next: OverlaySheetDetent, animated: Bool) {
        detent = next
        dragOffset = 0
        sheet.setDetent(next)

        let isOpen = next != .dismissed
        // The dial belongs to the FAB, which the open sheet hides.
        if isOpen { closeSpeedDial() }
        sheet.isHidden = false
        backdrop.isHidden = !isOpen
        if isOpen {
            inspector.startRefreshing()
        } else {
            inspector.stopRefreshing()
        }

        let animations = {
            self.layoutSheet(animated: false)
            self.backdrop.alpha = isOpen ? 1 : 0
            // The FAB is what the sheet came *from*; leaving it on top of the sheet would be a
            // second way to open something already open.
            self.floatingButton.alpha = isOpen ? 0 : 1
        }
        let completion: (Bool) -> Void = { _ in
            self.sheet.isHidden = !isOpen
            self.backdrop.isHidden = !isOpen
            if !isOpen { self.floatingButton.wakeUp() }
        }

        guard animated else {
            animations()
            completion(true)
            return
        }
        // The design's `cubic-bezier(0.34, 1.2, 0.64, 1)` — a slight overshoot.
        UIView.animate(
            withDuration: OverlayMotion.surface, delay: 0,
            usingSpringWithDamping: OverlayMotion.surfaceSpringDamping,
            initialSpringVelocity: OverlayMotion.surfaceSpringVelocity,
            options: [.allowUserInteraction], animations: animations, completion: completion
        )
    }

    private func applyDragOffset(_ offset: CGFloat) {
        dragOffset = offset
        layoutSheet(animated: false)
    }

    private func layoutSheet(animated: Bool) {
        guard sheet != nil else { return }
        let restingY = view.bounds.height - view.bounds.height * detent.heightRatio
        let targetY = restingY + dragOffset

        // `.expanded { height: 100% }` in the design still sits under the status bar / notch — the
        // 100% is the *design's* 100%, not "ignore the safe area". Clamp `y` at the safe-area top
        // (never `< safeAreaInsets.top`, and never past the bottom of the screen either).
        let minY = view.safeAreaInsets.top
        let y = max(minY, min(view.bounds.height, targetY))
        // `height` is derived from `y`, not from the detent's own ratio — the bottom edge is
        // *always* pinned to `view.bounds.height`. Deriving it from the ratio instead (the
        // previous shape of this method) held height fixed at whatever the pre-drag detent was
        // while only `y` moved during a live drag: dragging up from `.partial` toward `.expanded`
        // sled the whole sheet upward without it growing, opening a gap below its bottom edge that
        // showed whatever sits behind the overlay window rather than the sheet's own background —
        // reported as "the bottom lifts up and goes white" (ios-035). Pinning the bottom edge here
        // means the sheet always fills down to the screen edge, dragging or not.
        let height = view.bounds.height - y
        sheet.frame = CGRect(x: 0, y: y, width: view.bounds.width, height: height)
        // `content` gets its frame in the sheet's own `layoutSubviews`, which has not run yet for
        // the frame just assigned. Reading `content.bounds` here without forcing that pass gives
        // the **previous** layout's size, and the inspector ends up short — the list silently
        // clipped after a few rows, which looked like a table bug rather than a layout-order one.
        sheet.layoutIfNeeded()
        inspector.frame = sheet.content.bounds
    }

    // MARK: - Theme (FR-027e)

    /// Android's cycle (ios-133): system, light, dark, and round again. The choice is the
    /// tester's from here on, over the host's `config.themeMode`.
    private func toggleTheme() {
        OverlayThemeStore.chosenMode = themeMode.next
        setThemeMode(themeMode.next)
    }

    /// Shows `mode` now: the toggle, and `TestlabSDK.setThemeMode` from the host. Storing the choice is
    /// the caller's; this only repaints. Main thread.
    func setThemeMode(_ mode: TestlabSDKThemeMode) {
        guard isViewLoaded, sheet != nil else {
            themeMode = mode
            return
        }
        themeMode = mode
        sheet.themeMode = themeMode
        // Unpinned first for `system`, so the trait read next is what iOS says, not our own pin.
        applyThemeToWindow()
        applyTheme(OverlayTheme.theme(for: resolvedAppearance()))
    }

    /// What the current mode shows. For `system`, this controller's trait: the window is unpinned
    /// then, so that is the appearance iOS gives the app.
    private func resolvedAppearance() -> OverlayTheme.Appearance {
        OverlayThemeStore.appearance(
            for: themeMode, systemIsDark: traitCollection.userInterfaceStyle == .dark
        )
    }

    private func applyTheme(_ newTheme: OverlayTheme) {
        theme = newTheme
        sheet.apply(theme: theme)
        inspector.apply(theme: theme)
        floatingButton.apply(theme: theme)
        speedDial?.apply(theme: theme)
        applyThemeToWindow()
    }

    /// Once the view is in its window: pin the window, and for `system` read what iOS actually
    /// says rather than the screen's guess at `init`.
    func syncThemeWithWindow() {
        applyThemeToWindow()
        let appearance = resolvedAppearance()
        if appearance != theme.appearance { applyTheme(OverlayTheme.theme(for: appearance)) }
    }

    /// `system` follows iOS while the overlay is up: dark mode switched on in Control Centre
    /// repaints it, as Android's `isSystemInDarkTheme()` recomposes.
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        guard themeMode == .system, isViewLoaded, sheet != nil,
              traitCollection.userInterfaceStyle != previous?.userInterfaceStyle else { return }
        let appearance = resolvedAppearance()
        guard appearance != theme.appearance else { return }
        applyTheme(OverlayTheme.theme(for: appearance))
    }

    /// Styles the **overlay's own window**, never the host's. This is the line FR-027e draws: the
    /// tester's theme choice must not repaint the app under test. `system` leaves it unpinned.
    private func applyThemeToWindow() {
        view.window?.overrideUserInterfaceStyle = themeMode.windowStyle(for: theme)
    }

    @objc private func handleBackdropTap() {
        close()
    }

    // MARK: - Inspector modals (FR-027b)

    private func presentSortFilter(for inspector: InspectorView) {
        guard sortFilterSheet == nil else { return }

        let sheet = InspectorSortFilterSheet(
            tab: inspector.tab,
            trafficQuery: inspector.trafficQuery,
            logQuery: inspector.logQuery,
            // From the inspector, **not** the live store. In a replay the two are different, and
            // reading the store here offered the live session's endpoints over an archive that has
            // none of them (ios-025).
            endpoints: inspector.filterableEndpoints,
            tags: inspector.filterableTags,
            theme: theme
        )
        sheet.onChange = { [weak inspector] traffic, log in
            inspector?.update(trafficQuery: traffic)
            inspector?.update(logQuery: log)
        }
        sheet.onClose = { [weak self] in self?.dismissSortFilter() }
        sheet.frame = view.bounds
        view.addSubview(sheet)
        sortFilterSheet = sheet
    }

    private func dismissSortFilter() {
        sortFilterSheet?.removeFromSuperview()
        sortFilterSheet = nil
    }

    /// FR-027b: a per-tab clear "requiring explicit confirmation". The clear itself only ever
    /// happens in `onConfirm` — there is no path from the toolbar button to an emptied buffer.
    private func presentClearConfirmation(for inspector: InspectorView) {
        guard clearConfirmation == nil else { return }
        let store = TestlabSDKCore.shared.deviceStore
        let count: Int
        switch inspector.activeStoreTab {
        case .apiTraffic:
            // **Requests, not phase events.** The buffer holds several events per call, so
            // counting it tells a tester looking at 5 rows that 9 records will be discarded —
            // a number that matches nothing on their screen and reads as the SDK having found
            // something they cannot see.
            count = RequestFolder.fold(store?.live.apiLogEvents ?? []).count
        case .appLogs:
            count = store?.live.appLogEvents.count ?? 0
        case .userActions:
            count = store?.live.userActions.count ?? 0
        }

        // The wording moves to the call site with ios-097's extraction; it is unchanged, which is
        // what keeps `InspectorUIKitTests`' assertions on it valid as written.
        let confirmation = ConfirmationPopupView(
            title: "Clear \(inspector.tab.rawValue.lowercased())?",
            body: count == 0
                ? "There is nothing to clear."
                : "\(count) record\(count == 1 ? "" : "s") will be discarded. "
                    + "Crash reports and captures are not affected.",
            confirmTitle: "Clear",
            isConfirmEnabled: count > 0,
            theme: theme
        )
        confirmation.onCancel = { [weak self] in self?.dismissClearConfirmation() }
        confirmation.onConfirm = { [weak self, weak inspector] in
            inspector?.clearActiveTab()
            self?.dismissClearConfirmation()
        }
        confirmation.frame = view.bounds
        view.addSubview(confirmation)
        clearConfirmation = confirmation
    }

    private func dismissClearConfirmation() {
        clearConfirmation?.removeFromSuperview()
        clearConfirmation = nil
    }

    /// The full-screen record detail (FR-027c, FR-037a).
    ///
    /// Full-screen means the whole overlay window, over the sheet at whatever detent it was left
    /// at — so closing the detail returns the tester exactly where they were rather than
    /// collapsing the sheet under them.
    private func presentDetail(for subject: RecordDetailView.Subject, action: UserAction?) {
        guard recordDetail == nil else { return }
        let detail = RecordDetailView(subject: subject, action: action, theme: theme)
        detail.onClose = { [weak self] in self?.dismissDetail() }
        detail.onShare = { [weak self] text in self?.presentShareSheet(for: text) }
        // A drawn image body goes out as the picture itself (ios-145).
        detail.onShareImage = { [weak self] image in self?.presentShareSheet(items: [image]) }
        detail.onToast = { [weak self] text in self?.showToast(text) }
        // A response image's link, in the browser (ios-171). Android's toast when it cannot open.
        detail.onOpenURL = { [weak self] link in
            guard let url = URL(string: link) else {
                self?.showToast("Cannot open URL in browser")
                return
            }
            UIApplication.shared.open(url, options: [:]) { opened in
                if !opened { self?.showToast("Cannot open URL in browser") }
            }
        }
        detail.frame = view.bounds
        view.addSubview(detail)
        recordDetail = detail
    }

    private func dismissDetail() {
        recordDetail?.removeFromSuperview()
        recordDetail = nil
    }

    // MARK: - Captures (FR-040, FR-043, FR-046)

    /// Takes a screenshot of the host app. The overlay is excluded for free — it lives in its own
    /// window and is simply not among the host windows drawn (FR-046).
    ///
    /// The sheet is **not** hidden first. Quickstart Scenario 10 step 2 is explicitly "open the
    /// overlay so it is visible, then capture → the overlay is absent from the image", so hiding
    /// it would replace the property being demonstrated with stagecraft.
    private func captureScreenshot() {
        TestlabSDK.captureScreenshot { [weak self] result in
            switch result {
            case .success(let capture):
                self?.captureLibrary?.reload()
                // **A confirmation with nowhere to go is a dead end.** Android's snackbar carries
                // a Report action; on iOS that action's destination does not exist yet (ios-072
                // owns on-device bug reports), so this offers the reachable half — the library,
                // opened at the capture just taken. Labelled for what it does: an action saying
                // "Report" that opened a library would misname itself.
                // **`Report`, not `View` — the label ios-064 deferred.** That row shipped
                // `View` because the destination did not exist yet and an action naming a screen
                // it cannot reach is worse than a smaller one; ios-072's answer built the screen,
                // so the action now says what Android's says and does what Android's does.
                self?.showToast("Screenshot saved", actionTitle: "Report") { [weak self] in
                    self?.presentBugReport(attachments: [capture])
                }
            case .failure(let error):
                // FR-047: a blocked capture surfaces a clear, actionable message and never
                // disrupts the host.
                self?.showToast(error.message)
            }
        }
    }

    /// The speed dial's "Report bug" (ios-114, Android `4920b03`): the report opens with a
    /// screenshot of what the tester was looking at when they tapped, marked AUTO.
    ///
    /// **Ephemeral**, the way ios-104 made imports: bytes but no library record, so it is not in
    /// the library, is not counted against its cap, and goes if the report is not filed. Filing
    /// gives it a record (`source: .autoEvidence`, Android's `auto_evidence`) and attaches it.
    ///
    /// The overlay is not in it: the render enumerates host windows only, and the overlay has its
    /// own (FR-046). If there is nothing to render, the report opens without it rather than not
    /// at all; the tester asked for a report, and the screenshot was only a head start.
    ///
    /// **And the last seconds, as AUTO VIDEO** (ios-127, the video half of Android's `4920b03`):
    /// while the dashcam is recording, its ring is clipped at the tap. The report opens at once
    /// with a spinner card in the video's place, and the video replaces it about a second later.
    /// The clip is ephemeral too. If the report is gone or full by the time it lands, it is
    /// deleted, because nothing will ever claim it.
    private func reportBugWithEvidence(
        candidateWindows: [UIWindow]? = nil,
        dashcam: (ring: DashcamRing, queue: DispatchQueue)? = nil
    ) {
        guard bugReport == nil else { return }
        let stamp = TestlabSDKCore.shared.captureStamp()
        let screenContext = UserActionCapture.currentScreenContext()
        let clipSource = dashcam ?? liveDashcamRing()
        if let source = clipSource, let store = TestlabSDKCore.shared.deviceStore {
            pendingAutoVideo = true
            Dashcam.exportClip(
                from: source.ring, on: source.queue, store: store,
                stamp: stamp, screenContext: screenContext
            ) { [weak self] clip in
                DispatchQueue.main.async { self?.receiveAutoVideo(clip, store: store) }
            }
        }
        ScreenshotRecorder.capture(
            screenContext: screenContext,
            stamp: stamp,
            source: .autoEvidence,
            candidateWindows: candidateWindows
        ) { [weak self] result in
            guard let self = self else { return }
            guard self.bugReport == nil else {
                // Something opened a report while the bytes were being written. This capture
                // was never attached to anything, so it goes.
                if case .success(let capture) = result, let store = TestlabSDKCore.shared.deviceStore {
                    MediaImporter.discardUnfiled([capture], store: store)
                }
                return
            }
            switch result {
            case .success(let capture): self.presentBugReport(attachments: [capture])
            case .failure: self.presentBugReport()
            }
            self.bugReport?.showPendingVideo(self.pendingAutoVideo)
        }
    }

    /// A clip is in flight for the report being opened from "Report bug".
    private var pendingAutoVideo = false

    private func receiveAutoVideo(_ clip: ScreenCapture?, store: DeviceStore) {
        pendingAutoVideo = false
        bugReport?.showPendingVideo(false)
        guard let clip = clip else { return }
        guard let report = bugReport, report.attachAutoEvidence(clip) else {
            // Backed out already, or the report is full: nothing will ever claim these bytes.
            MediaImporter.discardUnfiled([clip], store: store)
            return
        }
    }

    private func liveDashcamRing() -> (ring: DashcamRing, queue: DispatchQueue)? {
        #if canImport(ReplayKit)
        return DashcamRecorder.shared.activeRing
        #else
        return nil
        #endif
    }

    /// The New Bug Report screen (ios-076), full-screen in the overlay's own window.
    ///
    /// The *affordances* that reach it are ios-080's — a row action, a detail button, the
    /// screenshot toast. This presents it, and the session name is resolved here rather than in the
    /// screen: ios-049's rule, and it resolves to the **attached capture's** session so a report
    /// filed on an archived capture is filed against that session rather than the live one.
    /// - Parameters:
    ///   - prefill: a report opened from a crash starts filled in (ios-180).
    ///   - onFiled: runs after a successful submit, before the toast.
    func presentBugReport(
        attachments: [ScreenCapture] = [],
        prefill: BugReportView.Prefill? = nil,
        session: UUID? = nil,
        onFiled: ((BugReport) -> Void)? = nil
    ) {
        guard bugReport == nil else { return }
        let sessionId = session ?? attachments.compactMap(\.sessionId).first
            ?? TestlabSDKCore.shared.deviceStore?.sessions.current.sessionId
        let name = sessionId.flatMap { id in
            TestlabSDKCore.shared.deviceStore?.sessions.all.first { $0.sessionId == id }?.name
        }
        let screen = BugReportView(
            attachments: attachments, sessionId: sessionId, sessionName: name, prefill: prefill, theme: theme
        )
        screen.onClose = { [weak self] in self?.dismissBugReport() }
        // Only raised when backing out would lose typed work — the screen decides that, the
        // controller owns the popup (ios-098), exactly as for the inspector's clear (FR-027b).
        screen.onConfirmDiscard = { [weak self] in self?.presentDiscardConfirmation() }
        screen.onAddEvidence = { [weak self] in self?.presentEvidenceSources() }
        screen.onSubmitted = { [weak self] report in
            self?.dismissBugReport()
            onFiled?(report)
            // **Actionable, because this is the only place the report can be shared from.** iOS
            // has no filed-bugs list — Android shares from its own — so without this the Markdown
            // ios-079 builds would have no reachable caller, which is the ios-076 trap in a
            // smaller form. The ios-064 toast carries it.
            self?.showToast("Bug filed (\(report.severity.label))", actionTitle: "Share") {
                [weak self] in self?.presentShareSheet(for: BugShareReport.build(bug: report))
            }
        }
        // **The toast *and* the sheet** (ios-077), which is what Android does: a bug report syncs
        // over the desktop socket, so submitting unpaired loses the sync path silently. The toast
        // says why nothing filed; the sheet is the way to fix it without leaving the form.
        //
        // Presented over the report rather than instead of it — the tester's title, description and
        // severity are still there when they come back, which is the whole reason not to bounce
        // them out to pair.
        screen.onRequiresPairing = { [weak self] in
            self?.showToast("Connect to a desktop to file a bug")
            self?.presentPairing()
        }
        // The test plan card, unpaired (ios-128): the same sheet over the same kept form, without
        // the toast, since nothing was refused.
        screen.onRequestPairing = { [weak self] in self?.presentPairing() }
        screen.onNotice = { [weak self] text in self?.showToast(text) }
        // A tapped video attachment plays in the same player as the library's (ios-137).
        screen.onPlayAttachment = { [weak self] url in self?.presentVideoPlayer(for: url) }
        // A diagnostics row opens the same detail screen as the inspector's (ios-178), with the
        // report's keyboard put away so it does not sit over the detail.
        // The upload goes on without the screen (ios-179, Android's toast).
        screen.onContinueInBackground = { [weak self] in
            self?.dismissBugReport()
            self?.showToast("Upload continuing in background")
        }
        screen.onOpenDetail = { [weak self, weak screen] subject, action in
            screen?.endEditing(true)
            self?.presentDetail(for: subject, action: action)
        }
        screen.frame = view.bounds
        view.addSubview(screen)
        bugReport = screen
        refreshBugReportRunner()
    }

    private func refreshBugReportRunner() {
        bugReport?.applyRunner(
            PairingCoordinator.shared.runnerState, isPaired: PairingCoordinator.shared.isPaired
        )
    }

    /// FR-027b's shape for a screen rather than a buffer: the report is only thrown away from
    /// `onConfirm`, so there is no path from the back chip to a lost report.
    private func presentDiscardConfirmation() {
        guard discardConfirmation == nil else { return }
        let popup = ConfirmationPopupView(
            title: "Discard this bug report?",
            // Names the work, not the screen. "Unsaved changes" is what a form says; this is a
            // report a tester wrote, and the sentence should sound like losing it.
            body: "The title, description and anything else you have filled in will be lost. "
                + "Library captures stay in the library.",
            confirmTitle: "Discard",
            theme: theme
        )
        popup.onCancel = { [weak self] in self?.dismissDiscardConfirmation() }
        popup.onConfirm = { [weak self] in
            self?.dismissDiscardConfirmation()
            self?.dismissBugReport()
        }
        popup.frame = view.bounds
        view.addSubview(popup)
        discardConfirmation = popup
    }

    private func dismissDiscardConfirmation() {
        discardConfirmation?.removeFromSuperview()
        discardConfirmation = nil
    }

    /// The one place a report's evidence comes from (ios-106): photo library or capture library.
    private func presentEvidenceSources() {
        guard let report = bugReport, evidenceSources == nil else { return }
        let tray = EvidenceSourceTray(photoState: report.photoLibraryState, theme: theme)
        tray.onClose = { [weak self] in self?.dismissEvidenceSources() }
        tray.onChoose = { [weak self] source in
            self?.dismissEvidenceSources()
            switch source {
            case .photoLibrary: self?.presentPhotoPicker()
            case .captureLibrary: self?.presentCapturePicker()
            }
        }
        tray.frame = view.bounds
        view.addSubview(tray)
        evidenceSources = tray
    }

    // MARK: - Group by (ios-148)

    private var groupModeTray: GroupModeTray?

    /// The tab's axes as radio choices. A choice regroups the list and closes the tray.
    private func presentGroupMode(for inspector: InspectorView) {
        guard groupModeTray == nil, !inspector.availableGroupModes.isEmpty else { return }
        let tray = GroupModeTray(
            modes: inspector.availableGroupModes, selected: inspector.effectiveGroupMode, theme: theme
        )
        tray.onClose = { [weak self] in self?.dismissGroupMode() }
        tray.onChoose = { [weak self, weak inspector] mode in
            inspector?.setGroupMode(mode)
            self?.dismissGroupMode()
        }
        tray.frame = view.bounds
        view.addSubview(tray)
        groupModeTray = tray
    }

    private func dismissGroupMode() {
        groupModeTray?.removeFromSuperview()
        groupModeTray = nil
    }

    private func dismissEvidenceSources() {
        evidenceSources?.removeFromSuperview()
        evidenceSources = nil
    }

    /// The capture library in pick mode, over the report (ios-106). What the report already holds
    /// from the library is pre-checked, so this is where a capture comes off it too.
    private func presentCapturePicker() {
        guard let report = bugReport, captureLibrary == nil else { return }
        let picker = CaptureLibraryView(theme: theme, picking: CaptureLibraryView.Picking(
            preselected: Set(report.attachments.filter { $0.source == .sdk }.map(\.captureId)),
            capacity: report.libraryPickCapacity
        ))
        picker.onClose = { [weak self] in self?.dismissCaptureLibrary() }
        picker.onPick = { [weak self, weak report] captures in
            report?.replaceLibraryAttachments(with: captures)
            self?.dismissCaptureLibrary()
        }
        picker.frame = view.bounds
        view.addSubview(picker)
        captureLibrary = picker
    }

    /// Raises the photo picker for ios-078, **from the overlay's own controller**.
    ///
    /// The same rule the share sheet follows: `UIActivityViewController` needs a presenter and
    /// this one is ours, inside the overlay's own window — the host's is never touched (FR-049b).
    /// The row that asked for this was parked for weeks on the belief that FR-049b forbade
    /// presenting at all; it forbids reaching for the *host's* controller.
    ///
    /// **Images only.** Android imports video too, which on iOS would mean a `.recording`
    /// capture, and none may exist until EX-001 concludes (FR-050b, 2026-08-03 Decision). The
    /// filter is set here rather than rejecting a video after the tester picked one.
    private func presentPhotoPicker() {
        guard #available(iOS 14, *) else { return }
        guard let report = bugReport, report.remainingAttachmentCapacity > 0 else { return }

        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = report.remainingAttachmentCapacity
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    /// Turns what the picker returned into captures and hands them to the report.
    ///
    /// Loading is asynchronous and off the main thread; the attach hops back, because it mutates
    /// a view. Anything that fails to load is skipped rather than failing the batch — a tester who
    /// picked three and got two is better served than one who got none and no reason.
    func importPickedImages(_ images: [UIImage]) {
        guard !images.isEmpty, let store = TestlabSDKCore.shared.deviceStore else { return }
        let sessionId = store.sessions.current.sessionId
        let imported = images.compactMap { image -> ScreenCapture? in
            switch MediaImporter.importImage(
                image, screenContext: "Photo library", sessionId: sessionId, store: store
            ) {
            case .success(let capture): return capture
            case .failure: return nil
            }
        }
        guard !imported.isEmpty else {
            showToast("Could not import that image")
            return
        }
        bugReport?.attach(imported)
    }

    private func dismissBugReport() {
        // Every way out comes through here, filed or not. Imports that never got a record were
        // never evidence, so their bytes go (ios-104); filed ones have records and stay.
        if let report = bugReport, let store = TestlabSDKCore.shared.deviceStore {
            MediaImporter.discardUnfiled(report.attachments, store: store)
        }
        // Takes the pairing sheet with it. It was raised *for* this screen, so leaving it floating
        // over the sheet the tester came from would be a control with nothing behind it.
        dismissPairing()
        bugReport?.removeFromSuperview()
        bugReport = nil
    }

    private func presentCaptureLibrary(revealing captureId: UUID? = nil) {
        guard captureLibrary == nil else { return }
        let library = CaptureLibraryView(theme: theme)
        if let captureId = captureId { library.reveal(captureId: captureId) }
        library.onClose = { [weak self] in self?.dismissCaptureLibrary() }
        library.onShare = { [weak self] url in self?.presentShareSheet(forFile: url) }
        library.onPlay = { [weak self] url in self?.presentVideoPlayer(for: url) }
        // Dismiss the library first: the report screen is presented in the same window, and
        // leaving the library underneath means the tester's back chip returns to a list they were
        // done with rather than to where they started.
        library.onReport = { [weak self] captures in
            self?.dismissCaptureLibrary()
            self?.presentBugReport(attachments: captures)
        }
        library.frame = view.bounds
        view.addSubview(library)
        captureLibrary = library
    }

    private func dismissCaptureLibrary() {
        captureLibrary?.removeFromSuperview()
        captureLibrary = nil
    }

    // MARK: - Speed dial (ios-100)

    private func toggleSpeedDial() {
        speedDial == nil ? presentSpeedDial() : closeSpeedDial()
    }

    /// Below the FAB, so the FAB (now an X) stays on top of the items it anchors. Above the toast?
    /// No: a toast is added later and stays on top, which is what ios-083 pins.
    private func presentSpeedDial() {
        let dial = FABSpeedDial(theme: theme, isRecording: ManualRecording.shared.isRecording)
        dial.onSelect = { [weak self] item in
            self?.closeSpeedDial()
            switch item {
            case .screenshot: self?.captureScreenshot()
            case .record:
                if ManualRecording.shared.isRecording {
                    self?.stopManualRecording()
                } else {
                    self?.startManualRecording()
                }
            case .reportBug: self?.reportBugWithEvidence()
            case .dashboard: self?.open()
            }
        }
        dial.frame = view.bounds
        view.insertSubview(dial, belowSubview: floatingButton)
        speedDial = dial
        floatingButton.setDialOpen(true)
        dial.layout(around: floatingButton.frame, in: view.bounds)
        dial.animateIn(from: CGPoint(x: floatingButton.frame.midX, y: floatingButton.frame.midY))
    }

    // MARK: - Manual recording (ios-082, FR-041, FR-045, FR-045a)

    /// Starts a manual recording from the dashcam's capture. When it cannot start, the tester is
    /// told why (FR-050b): off in this app, declined, or still starting. What the FAB shows then
    /// follows `ManualRecording`'s own state (`followRecording`), the same for a recording the
    /// host starts through `TestlabSDK.startRecording` (ios-139).
    private func startManualRecording(source: ManualFrameSource? = nil) {
        switch TestlabSDK.startRecording(source: source) {
        case .success: break
        case .failure(let error): showToast(error.message)
        }
    }

    private func stopManualRecording() {
        TestlabSDK.stopRecording()
    }

    /// The FAB and the toast, from the core's state. The limit (FR-045a) and the stop on leaving
    /// the app (FR-045) are the core's too, so they hold in `headless` mode as well (ios-139).
    private func followRecording() {
        ManualRecording.shared.onStateChange = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .recording:
                self.floatingButton.setRecording(elapsed: 0)
                self.recordingTimer?.invalidate()
                self.recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    self?.recordingTick()
                }
            case .stopping:
                self.recordingTimer?.invalidate()
                self.recordingTimer = nil
                self.floatingButton.setStopping(true)
            case .idle:
                self.floatingButton.setStopping(false)
                self.floatingButton.setRecording(elapsed: nil)
            }
        }
        ManualRecording.shared.onFinished = { [weak self] capture, reason in
            guard let self = self else { return }
            guard let capture = capture else {
                self.showToast("The recording could not be saved.")
                return
            }
            self.captureLibrary?.reload()
            // Android's two messages, without its "Test Lab:" prefix, as the screenshot's toast
            // already drops it; and the screenshot's Report action, for the same reason.
            let message = reason == .limit ? "Recording stopped (limit reached)" : "Recording saved"
            self.showToast(message, actionTitle: "Report") { [weak self] in
                self?.presentBugReport(attachments: [capture])
            }
        }
        // A recording already running when the overlay loads (the host started it first).
        if let elapsed = ManualRecording.shared.elapsed() {
            floatingButton.setRecording(elapsed: elapsed)
            recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.recordingTick()
            }
        }
    }

    /// The clock only: the limit is the core's.
    private func recordingTick(now: Date = Date()) {
        guard let elapsed = ManualRecording.shared.elapsed(now: now) else {
            recordingTimer?.invalidate()
            recordingTimer = nil
            return
        }
        floatingButton.setRecording(elapsed: elapsed)
    }

    private func closeSpeedDial() {
        guard let dial = speedDial else { return }
        dial.removeFromSuperview()
        speedDial = nil
        floatingButton.setDialOpen(false)
    }

    /// The FAB's long-press since ios-100 (Android `b605817`; it was ios-036's double-tap). A way to
    /// silence capture mid-flow without opening the dashboard. `sheet.pausedBanner` already
    /// reflects `captureGate.onChange` (FR-050b), so this only has to flip the gate and confirm the
    /// action; the banner and the FAB's own paused state (`setPaused`, ios-001) update themselves.
    private func toggleCapturePauseFromFAB() {
        if TestlabSDKCore.shared.captureGate.isPaused {
            TestlabSDK.resumeCapture()
            showToast("Capture resumed")
        } else {
            TestlabSDK.pauseCapture()
            showToast("Capture paused")
        }
    }

    /// A brief message over the sheet. Not an alert: a `UIAlertController` needs a presenting
    /// controller and steals focus for something the tester does not need to acknowledge.
    private func showToast(
        _ text: String, actionTitle: String? = nil, onAction: (() -> Void)? = nil
    ) {
        toast?.removeFromSuperview()
        let label = ToastView(
            text: text, actionTitle: actionTitle, theme: theme, onAction: onAction
        )
        label.frame = view.bounds
        view.addSubview(label)
        toast = label
        // The toast decides its own lifetime: a confirmation is read, an action has to be reached
        // (ios-064).
        label.dismiss(after: label.dismissDelay) { [weak self, weak label] in
            if self?.toast === label { self?.toast = nil }
        }
    }

    /// `UIActivityViewController` needs a presenting view controller — and this one is **ours**,
    /// inside the overlay's own window. The host's is never touched (FR-049b).
    /// FR-048: a capture leaves the device **only** on an explicit action, and this is one — the
    /// tester chose Share on a specific capture.
    // MARK: - Pairing (FR-016, FR-016a, FR-027b)

    /// One tap: pair when there is no connection, disconnect when there is.
    /// A live pairing asks first (ios-181, Android `48e9f2a`): one stray tap used to end the
    /// stream and drop the credential. A dial still in progress has nothing to lose, so it stops
    /// at once, as on Android, where only `wsConnected` asks.
    private func handleConnection(_ state: TransportState) {
        switch state {
        case .paired:
            confirmDisconnect()
        case .connecting, .handshaking, .reconnecting:
            disconnect()
        case .idle, .refused:
            presentPairing()
        }
    }

    private func disconnect() {
        PairingCoordinator.shared.disconnect()
        showToast("Disconnected from the desktop")
    }

    /// Android's `disconnectConfirmPopup`, less its last clause: Android's disconnect clears the
    /// pairing credential, iOS's keeps it so the next launch reconnects (ios-117). Saying it is
    /// cleared would be false here.
    private func confirmDisconnect() {
        guard disconnectConfirmation == nil else { return }
        let popup = ConfirmationPopupView(
            title: "Disconnect from Desktop?",
            body: "Are you sure you want to disconnect from the desktop session? Active live "
                + "streaming will stop.",
            confirmTitle: "Disconnect",
            theme: theme
        )
        popup.onCancel = { [weak self] in self?.dismissDisconnectConfirmation() }
        popup.onConfirm = { [weak self] in
            self?.dismissDisconnectConfirmation()
            self?.disconnect()
        }
        popup.frame = view.bounds
        view.addSubview(popup)
        disconnectConfirmation = popup
    }

    private func dismissDisconnectConfirmation() {
        disconnectConfirmation?.removeFromSuperview()
        disconnectConfirmation = nil
    }

    private func presentPairing() {
        guard pairing == nil else { return }
        let view = PairingView(theme: theme)
        view.onClose = { [weak self] in self?.closePairingSheet() }
        view.onPaired = { [weak self, weak view] payload in
            guard let self = self, let view = view else { return }
            // The sheet stays up until the connection settles (Android `6ef0500`, ios-116): a
            // sheet that vanished at the scan left the tester guessing whether it worked.
            self.isPairingAttempt = true
            view.showConnecting()
            self.showToast("QR code detected. Connecting to desktop...")
            PairingCoordinator.shared.pair(with: payload)
        }
        view.frame = self.view.bounds
        self.view.addSubview(view)
        pairing = view
    }

    /// Android's toasts and outcomes for an attempt started in the sheet (`7feea9a`, `6ef0500`).
    ///
    /// **Unreachable is the case iOS said nothing about.** The transport retries a drop forever,
    /// which is right for a desktop that went away. Before the first `paired`, though, it
    /// means every route failed, and a single-use token will not work on a retry anyway. So the
    /// attempt stops and the tester is told, instead of the SDK retrying out of sight.
    private func followPairingAttempt(_ state: TransportState) {
        guard isPairingAttempt else { return }
        switch state {
        case .paired:
            isPairingAttempt = false
            dismissCancelPairingConfirmation()
            dismissPairing()
            showToast("Paired successfully with desktop!")
        case .refused(let reason):
            isPairingAttempt = false
            dismissCancelPairingConfirmation()
            pairing?.attemptFailed(reason)
            showToast("Pairing failed: desktop rejected connection")
        case .reconnecting:
            isPairingAttempt = false
            dismissCancelPairingConfirmation()
            PairingCoordinator.shared.disconnect()
            pairing?.attemptFailed(
                "Could not reach the desktop. Check it is running and reachable, then try again."
            )
            showToast("Connection error: unable to reach desktop")
        case .idle:
            // Stopped from elsewhere mid-attempt: the host calling `TestlabSDK.unpair()`, say. A new
            // attempt never passes through `.idle`, so this is always the end of this one. Left
            // alone, the sheet sat on "Connecting…" for good and asked "Cancel Pairing?" about
            // nothing (Android `fc80076`, ios-131).
            isPairingAttempt = false
            dismissCancelPairingConfirmation()
            pairing?.attemptFailed("Pairing was stopped. Scan the code again to pair.")
        case .connecting, .handshaking:
            break
        }
    }

    /// Close, unless an attempt is in flight: then ask, as Android does (`7feea9a`).
    private func closePairingSheet() {
        guard isPairingAttempt else {
            dismissPairing()
            return
        }
        guard cancelPairingConfirmation == nil else { return }
        let popup = ConfirmationPopupView(
            title: "Cancel Pairing?",
            body: "A connection attempt is in progress. Do you want to cancel pairing?",
            confirmTitle: "Cancel Pairing",
            cancelTitle: "Keep Waiting",
            theme: theme
        )
        popup.onCancel = { [weak self] in self?.dismissCancelPairingConfirmation() }
        popup.onConfirm = { [weak self] in
            guard let self = self else { return }
            self.dismissCancelPairingConfirmation()
            self.isPairingAttempt = false
            PairingCoordinator.shared.disconnect()
            self.dismissPairing()
            self.showToast("Pairing cancelled")
        }
        popup.frame = view.bounds
        view.addSubview(popup)
        cancelPairingConfirmation = popup
    }

    private func dismissCancelPairingConfirmation() {
        cancelPairingConfirmation?.removeFromSuperview()
        cancelPairingConfirmation = nil
    }

    private func dismissPairing() {
        // Taking the sheet away (the bug report closing it, say) leaves the attempt to run on;
        // there is just no sheet left to report into.
        isPairingAttempt = false
        dismissCancelPairingConfirmation()
        pairing?.removeFromSuperview()
        pairing = nil
    }

    // MARK: - Session history (FR-027d)

    /// The archived session being replayed, or `nil` for the live one.
    private var viewingSession: RecordedSession?

    private func presentSessionHistory() {
        guard sessionHistory == nil, let store = TestlabSDKCore.shared.deviceStore else { return }
        let sheetView = SessionHistorySheet(
            sessions: store.sessions.all,
            currentId: store.sessions.current.sessionId,
            viewingId: viewingSession?.sessionId ?? store.sessions.current.sessionId,
            maxSessions: store.sessions.maxSessions,
            theme: theme
        )
        sheetView.onClose = { [weak self] in self?.dismissSessionHistory() }
        sheetView.onSelect = { [weak self] session in self?.open(session) }
        sheetView.onRename = { [weak self] session in self?.presentRename(of: session) }
        sheetView.onDelete = { [weak self] session in self?.confirmDelete(of: session) }
        sheetView.frame = view.bounds
        view.addSubview(sheetView)
        sessionHistory = sheetView
    }

    private func dismissSessionHistory() {
        sessionHistory?.removeFromSuperview()
        sessionHistory = nil
    }

    /// Opens a session: the live one leaves read-only mode, an archived one enters it.
    private func open(_ session: RecordedSession) {
        dismissSessionHistory()
        guard let store = TestlabSDKCore.shared.deviceStore else { return }

        if store.sessions.isCurrent(session.sessionId) {
            exitReadOnly()
            return
        }
        guard let window = store.sessions.window(for: session.sessionId) else {
            // The index entry outlived its file — swept, or never written. Said out loud rather
            // than opening an empty archive that reads as "this session captured nothing".
            showToast("That session's records are no longer on the device")
            return
        }
        viewingSession = session
        inspector.replay(window)
        sheet.readOnlyBanner.show(sessionName: session.name)
        sheet.setConnectionEnabled(false)
        refreshSessionChip()
        view.setNeedsLayout()
    }

    /// FR-027d's explicit way back to the live session.
    private func exitReadOnly() {
        guard viewingSession != nil else { return }
        viewingSession = nil
        inspector.replay(nil)
        sheet.readOnlyBanner.show(sessionName: nil)
        sheet.setConnectionEnabled(true)
        refreshSessionChip()
        view.setNeedsLayout()
    }

    /// Over the history, which stays open underneath (ios-143), as Android's rename dialog opens
    /// over its sheet. It used to close the sheet first and re-open it after a save, so a cancel
    /// dropped the tester out of the list they were tidying.
    private func presentRename(of session: RecordedSession) {
        let prompt = SessionRenamePrompt(session: session, theme: theme)
        prompt.onCancel = { [weak self] in self?.dismissRename() }
        prompt.onCommit = { [weak self] name in
            guard let self = self else { return }
            let renamed = TestlabSDKCore.shared.deviceStore?.sessions.rename(
                session.sessionId, to: name
            ) ?? false
            self.dismissRename()
            guard renamed else { return self.showToast("A session needs a name") }
            // The desktop's Log Inspector names it too (ios-185, Android `bf8bc48`).
            PairingCoordinator.shared.syncSessionName(
                sessionId: session.sessionId,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            // The banner and chip name the session, so both are stale the moment it is renamed.
            if self.viewingSession?.sessionId == session.sessionId {
                self.viewingSession?.name = name
                self.sheet.readOnlyBanner.show(sessionName: name)
            }
            self.refreshSessionChip()
            // The row updates in place: the same sheet, the new name.
            if let store = TestlabSDKCore.shared.deviceStore {
                self.sessionHistory?.update(
                    sessions: store.sessions.all,
                    viewingId: self.viewingSession?.sessionId ?? store.sessions.current.sessionId
                )
            }
        }
        prompt.frame = view.bounds
        view.addSubview(prompt)
        sessionRename = prompt
    }

    private func sessionWasRenamedElsewhere(_ sessionId: UUID) {
        guard let store = TestlabSDKCore.shared.deviceStore,
              let session = store.sessions.all.first(where: { $0.sessionId == sessionId })
        else { return }
        if viewingSession?.sessionId == sessionId {
            viewingSession?.name = session.name
            sheet.readOnlyBanner.show(sessionName: session.name)
        }
        refreshSessionChip()
        sessionHistory?.update(
            sessions: store.sessions.all,
            viewingId: viewingSession?.sessionId ?? store.sessions.current.sessionId
        )
    }

    private func dismissRename() {
        sessionRename?.removeFromSuperview()
        sessionRename = nil
    }

    /// **Asks first (ios-103).** ios-058 spent a whole row arguing that a session archive is
    /// durable data the tester deliberately kept — that archiving *refuses* at the cap rather than
    /// evicting, because "an archive that vanishes is not the same as a ring buffer wrapping" —
    /// and the delete button beside it then destroyed one silently.
    ///
    /// The same asymmetry ios-097 found for captures, on the screen that wrote the argument.
    /// Android reached the same place at `9c6dcf5`, unifying five confirmations onto one popup.
    ///
    /// Only ever an archive: `SessionRow` hides its delete for the live session.
    private func confirmDelete(of session: RecordedSession) {
        guard discardConfirmation == nil else { return }
        let popup = ConfirmationPopupView(
            title: "Delete this session?",
            // Names the session, because a tester with a dozen archives is choosing between them,
            // and names the records, because that is the part they cannot get back.
            body: "\(session.name) and the records archived with it are removed from this device. "
                + "This cannot be undone.",
            confirmTitle: "Delete",
            theme: theme
        )
        popup.onCancel = { [weak self] in self?.dismissDiscardConfirmation() }
        popup.onConfirm = { [weak self] in
            self?.dismissDiscardConfirmation()
            self?.delete(session)
        }
        popup.frame = view.bounds
        view.addSubview(popup)
        discardConfirmation = popup
    }

    private func delete(_ session: RecordedSession) {
        guard let store = TestlabSDKCore.shared.deviceStore else { return }
        // Deleting the session on screen would leave the inspector replaying records that no
        // longer exist, so it returns to live first.
        if viewingSession?.sessionId == session.sessionId { exitReadOnly() }
        guard store.sessions.delete(session.sessionId) else { return }
        sessionHistory?.update(
            sessions: store.sessions.all,
            viewingId: viewingSession?.sessionId ?? store.sessions.current.sessionId
        )
        showToast("Session deleted")
    }

    private func refreshSessionChip() {
        guard let store = TestlabSDKCore.shared.deviceStore else {
            sheet.applySession(name: "No session", isLive: true)
            return
        }
        let session = viewingSession ?? store.sessions.current
        sheet.applySession(name: session.name, isLive: viewingSession == nil)
    }

    // MARK: - Crash history (FR-038a)

    /// Reached from its own header button, not from the session chip: crash history and session
    /// history are different screens over different stores. A full page since ios-151, like the
    /// capture library and Android's `CrashHistoryScreen`.
    private func presentCrashHistory() {
        guard crashHistory == nil, let store = TestlabSDKCore.shared.deviceStore else { return }
        let page = CrashHistoryView(crashes: store.crashes.all, theme: theme)
        page.onClose = { [weak self] in self?.dismissCrashHistory() }
        page.onSelect = { [weak self] crash in self?.presentCrashReport(for: crash) }
        page.onDelete = { [weak self] crash in self?.confirmDelete(of: crash) }
        page.onClearAll = { [weak self] in self?.confirmClearAllCrashes() }
        page.frame = view.bounds
        view.addSubview(page)
        crashHistory = page
    }

    private func dismissCrashHistory() {
        crashHistory?.removeFromSuperview()
        crashHistory = nil
    }

    /// Over the history page, when it is open, so the report's back returns to the list as
    /// Android's `CrashReportDetailScreen` does (ios-151).
    private func presentCrashReport(for crash: CrashReport) {
        guard crashReport == nil else { return }
        let report = CrashReportView(crash: crash, theme: theme)
        report.onClose = { [weak self] in self?.dismissCrashReport() }
        // The same detail screen the inspector opens. A crash's records are records.
        report.onOpenDetail = { [weak self] subject, action in
            self?.presentDetail(for: subject, action: action)
        }
        report.onSynced = { [weak self] in self?.showToast("Crash synced to desktop") }
        report.onReportBug = { [weak self] crash in self?.reportBug(from: crash) }
        report.onRequestPairing = { [weak self] in self?.presentPairing() }
        report.onShare = { [weak self] text in self?.presentShareSheet(for: text) }
        report.onPlayRecording = { [weak self] url in self?.presentVideoPlayer(for: url) }
        report.onDelete = { [weak self] crash in self?.confirmDelete(of: crash) }
        report.frame = view.bounds
        view.addSubview(report)
        crashReport = report
    }

    /// REPORT BUG on a crash (ios-180, Android `c7249d1`): a report prefilled from the crash, with
    /// its video when one was kept, filed against the crash's session. Filing it syncs the crash
    /// too, as Android's `onSubmitSuccess` calls `sendCrashReportDirect`.
    private func reportBug(from crash: CrashReport) {
        let video: ScreenCapture?
        if case .video(let capture) = CrashVideoCard.state(for: crash) { video = capture } else { video = nil }
        presentBugReport(
            attachments: video.map { [$0] } ?? [],
            prefill: CrashReportView.bugPrefill(for: crash),
            session: crash.sessionId
        ) { [weak self] _ in
            PairingCoordinator.shared.syncCrash(crash)
            self?.crashReport?.refreshSyncState()
            self?.crashTray?.refreshSyncState()
        }
    }

    private func dismissCrashReport() {
        crashReport?.removeFromSuperview()
        crashReport = nil
    }

    /// ios-115: a crash report can be deleted, from its row or from its own screen, and never
    /// without asking. Android had both deletes and put them behind `SdkConfirmPopup` at
    /// `3593bcb`; iOS had neither, so this is built on ios-097's popup from the start, the lesson
    /// ios-103 learned when a delete shipped first and its confirmation came later.
    ///
    /// Shares the discard popup's slot, as the session delete does: only one can be up.
    private func confirmDelete(of crash: CrashReport) {
        guard discardConfirmation == nil else { return }
        let popup = ConfirmationPopupView(
            title: "Delete this crash report?",
            // Names which crash, because the list can hold fifty that look alike from the title,
            // and what goes with it: the stack trace and the activity captured around it.
            body: "\(crash.exceptionType) from \(CrashReportView.crashedAtText(crash.crashedAt)) "
                + "is removed from this device with its stack trace and captured activity. "
                + "This cannot be undone.",
            confirmTitle: "Delete",
            theme: theme
        )
        popup.onCancel = { [weak self] in self?.dismissDiscardConfirmation() }
        popup.onConfirm = { [weak self] in
            self?.dismissDiscardConfirmation()
            self?.delete(crash)
        }
        popup.frame = view.bounds
        view.addSubview(popup)
        discardConfirmation = popup
    }

    /// ios-119: Android's `CLEAR ALL`, asked first like every other destructive action here.
    /// The count is the number of rows on screen, so the tester can check it against the list.
    private func confirmClearAllCrashes() {
        guard discardConfirmation == nil,
              let count = TestlabSDKCore.shared.deviceStore?.crashes.all.count, count > 0 else { return }
        let popup = ConfirmationPopupView(
            title: "Clear crash history?",
            body: "\(count) crash report\(count == 1 ? "" : "s") "
                + "\(count == 1 ? "is" : "are") removed from this device with "
                + "\(count == 1 ? "its" : "their") stack traces and captured activity. "
                + "This cannot be undone.",
            confirmTitle: "Clear",
            theme: theme
        )
        popup.onCancel = { [weak self] in self?.dismissDiscardConfirmation() }
        popup.onConfirm = { [weak self] in
            self?.dismissDiscardConfirmation()
            self?.clearAllCrashes()
        }
        popup.frame = view.bounds
        view.addSubview(popup)
        discardConfirmation = popup
    }

    private func clearAllCrashes() {
        guard let store = TestlabSDKCore.shared.deviceStore else { return }
        store.crashes.removeAll()
        crashHistory?.update(crashes: store.crashes.all)
        showToast("Crash history cleared")
    }

    private func delete(_ crash: CrashReport) {
        guard let store = TestlabSDKCore.shared.deviceStore,
              store.crashes.delete(crash.crashId) else { return }
        // The report on screen is the one just deleted, so it goes, back to the list under it,
        // which loses the row.
        if crashReport?.crashId == crash.crashId { dismissCrashReport() }
        crashHistory?.update(crashes: store.crashes.all)
        showToast("Crash report deleted")
    }

    // MARK: - Test cases (FR-012a, FR-012b)

    /// The prompt is presented over the overlay **whatever the sheet is doing** — a pushed case is
    /// the desktop asking a question, and it must not wait for the tester to happen to open the
    /// inspector. The overlay's window already sits above the host in both host styles (FR-049b).
    private func presentTestCasePrompt(for testCase: PushedTestCase) {
        // A second push while one is unanswered replaces it: the desktop moved on, and answering
        // a case that is no longer the one being asked about would report the wrong id.
        testCasePrompt?.removeFromSuperview()

        let prompt = TestCasePromptView(testCase: testCase, theme: theme)
        prompt.onAccept = { [weak self] in self?.answerTestCase(testCase, accepted: true) }
        prompt.onDecline = { [weak self] in self?.answerTestCase(testCase, accepted: false) }
        prompt.frame = view.bounds
        view.addSubview(prompt)
        testCasePrompt = prompt
    }

    private func answerTestCase(_ testCase: PushedTestCase, accepted: Bool) {
        PairingCoordinator.shared.respond(to: testCase, accepted: accepted)
        testCasePrompt?.removeFromSuperview()
        testCasePrompt = nil
        // Said out loud either way: a decline that looked like nothing happening would have the
        // tester wondering whether the desktop was told.
        showToast(accepted ? "Test case accepted" : "Test case declined")
    }

    private func presentShareSheet(forFile url: URL) {
        presentShareSheet(items: [url])
    }

    private func presentShareSheet(for text: String) {
        presentShareSheet(items: [text])
    }

    /// A recording, full screen (ios-125): the system player, presented from the overlay's **own**
    /// controller, as the share sheet is. The host's hierarchy is never touched (FR-049b). It
    /// starts playing at once, because the tester tapped play.
    private func presentVideoPlayer(for url: URL) {
        let player = AVPlayerViewController()
        player.player = AVPlayer(url: url)
        present(player, animated: true) { player.player?.play() }
        videoPlayer = player
    }

    private func presentShareSheet(items: [Any]) {
        lastSharedItems = items
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // Required on iPad, where a share sheet is a popover and crashes without an anchor.
        activity.popoverPresentationController?.sourceView = view
        activity.popoverPresentationController?.sourceRect = CGRect(
            x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1
        )
        present(activity, animated: true)
    }

    // MARK: - Test seams

    var floatingButtonForTesting: OverlayFloatingButton { floatingButton }
    /// ios-125 — the player the crash video's tap presented, if any.
    var videoPlayerForTesting: AVPlayerViewController? { videoPlayer }
    var lastSharedItemsForTesting: [Any]? { lastSharedItems }
    var groupModeTrayForTesting: GroupModeTray? { groupModeTray }
    var sheetForTesting: OverlaySheetView { sheet }
    func presentCaptureLibraryForTesting() { presentCaptureLibrary() }
    var inspectorForTesting: InspectorView { inspector }
    var statusIsRefreshingForTesting: Bool { inspector.isRefreshing }
    var sortFilterSheetForTesting: InspectorSortFilterSheet? { sortFilterSheet }
    var clearConfirmationForTesting: ConfirmationPopupView? { clearConfirmation }
    /// ios-098 — the discard popup and the two ways out of it.
    var discardConfirmationForTesting: ConfirmationPopupView? { discardConfirmation }
    func confirmDiscardForTesting() { discardConfirmation?.simulateConfirmForTesting() }
    /// ios-103 — the session-delete confirmation shares the discard popup's slot: only one of
    /// them can be up, because each belongs to a screen the other cannot be over.
    var deleteSessionConfirmationForTesting: ConfirmationPopupView? { discardConfirmation }
    /// ios-115 — the crash-delete confirmation, in the same slot.
    var deleteCrashConfirmationForTesting: ConfirmationPopupView? { discardConfirmation }
    /// ios-119 — "Clear all" asks in the same slot.
    var clearCrashesConfirmationForTesting: ConfirmationPopupView? { discardConfirmation }
    func cancelDiscardForTesting() { discardConfirmation?.simulateCancelForTesting() }
    var recordDetailForTesting: RecordDetailView? { recordDetail }
    func closeDetailForTesting() { dismissDetail() }
    /// ios-078 — the half of the picker flow a test can reach: everything after the tester picked.
    func simulatePickedImagesForTesting(_ images: [UIImage]) { importPickedImages(images) }
    var pairingForTesting: PairingView? { pairing }
    /// ios-116 — the attempt, its confirmation, and the transport states that settle it.
    var isPairingAttemptForTesting: Bool { isPairingAttempt }
    var cancelPairingConfirmationForTesting: ConfirmationPopupView? { cancelPairingConfirmation }
    var disconnectConfirmationForTesting: ConfirmationPopupView? { disconnectConfirmation }
    func simulateTransportStateForTesting(_ state: TransportState) { followPairingAttempt(state) }
    var testCasePromptForTesting: TestCasePromptView? { testCasePrompt }
    var sessionHistoryForTesting: SessionHistorySheet? { sessionHistory }
    var sessionRenameForTesting: SessionRenamePrompt? { sessionRename }
    var crashHistoryForTesting: CrashHistoryView? { crashHistory }
    var crashReportForTesting: CrashReportView? { crashReport }
    var crashTrayForTesting: CrashTray? { crashTray }
    /// Re-runs the launch-time check, so a test can arrange a crash and then ask.
    func simulateLaunchCrashCheckForTesting() { presentCrashTrayIfACrashIsWaiting() }
    func simulateCloseCrashTrayForTesting() { dismissCrashTray() }
    func tapCrashHistoryButtonForTesting() { sheet.simulateCrashHistoryTapForTesting() }
    var readOnlyBannerForTesting: ReadOnlyBanner { sheet.readOnlyBanner }
    var pausedBannerForTesting: CapturePausedBanner { sheet.pausedBanner }
    var viewingSessionForTesting: RecordedSession? { viewingSession }
    func tapSessionChipForTesting() { sheet.simulateSessionTapForTesting() }
    var testBannerForTesting: ActiveTestBanner { sheet.testBanner }
    func tapConnectionRowForTesting() { sheet.simulateConnectionTapForTesting() }
    var toastTextForTesting: String? { toast?.text }
    var toastForTesting: ToastView? { toast }
    var toastActionTitleForTesting: String? { toast?.actionTitleForTesting }
    var toastDismissDelayForTesting: TimeInterval? { toast?.dismissDelay }
    func tapToastActionForTesting() { toast?.simulateActionTapForTesting() }
    func showToastForTesting(_ text: String) { showToast(text) }
    /// With an action, through the **same** path production uses — including `dismiss(after:)`,
    /// which is where ios-094's inert-action defect lived.
    func showActionableToastForTesting(
        _ text: String, actionTitle: String, onAction: @escaping () -> Void
    ) {
        showToast(text, actionTitle: actionTitle, onAction: onAction)
    }
    var captureLibraryForTesting: CaptureLibraryView? { captureLibrary }
    var bugReportForTesting: BugReportView? { bugReport }
    var evidenceSourcesForTesting: EvidenceSourceTray? { evidenceSources }
    var speedDialForTesting: FABSpeedDial? { speedDial }
    func presentBugReportForTesting(attachments: [ScreenCapture] = []) {
        presentBugReport(attachments: attachments)
    }
    func captureScreenshotForTesting() { captureScreenshot() }
    /// ios-082 — a recording from the test's own frame source; the clock's tick, on demand.
    func startManualRecordingForTesting(source: ManualFrameSource) { startManualRecording(source: source) }
    func recordingTickForTesting(now: Date) { recordingTick(now: now) }
    /// ios-114 — the speed dial's "Report bug", with the host windows a test can supply.
    func reportBugWithEvidenceForTesting(
        candidateWindows: [UIWindow]? = nil, dashcam: (ring: DashcamRing, queue: DispatchQueue)? = nil
    ) {
        reportBugWithEvidence(candidateWindows: candidateWindows, dashcam: dashcam)
    }

    func toggleThemeForTesting() { toggleTheme() }
    /// Runs the trait path as iOS would after the system appearance changes.
    func systemAppearanceChangedForTesting(previous: UITraitCollection?) {
        traitCollectionDidChange(previous)
    }
    func settleForTesting(_ detent: OverlaySheetDetent) { settle(to: detent) }

    /// Feeds a drag offset straight into `layoutSheet`, the same way `sheet.onDragged` does mid-
    /// gesture — without needing a real pan gesture, which (like every touch-driven interaction in
    /// this overlay) cannot be delivered from a test.
    func simulateDragOffsetForTesting(_ offset: CGFloat) { applyDragOffset(offset) }
}

@available(iOS 14, *)
extension OverlayRootViewController: PHPickerViewControllerDelegate {

    /// Dismiss first, then load: the picker is the tester's modal and should not sit there while
    /// bytes decode.
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard !results.isEmpty else { return }

        let group = DispatchGroup()
        var images: [UIImage] = []
        let lock = NSLock()
        for result in results where result.itemProvider.canLoadObject(ofClass: UIImage.self) {
            group.enter()
            result.itemProvider.loadObject(ofClass: UIImage.self) { object, _ in
                defer { group.leave() }
                guard let image = object as? UIImage else { return }
                lock.lock()
                images.append(image)
                lock.unlock()
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.importPickedImages(images)
        }
    }
}

#endif

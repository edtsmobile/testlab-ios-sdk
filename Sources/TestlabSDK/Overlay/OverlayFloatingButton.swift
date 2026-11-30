#if canImport(UIKit)
import UIKit

/// The floating action button the overlay is reached from (FR-027a): draggable anywhere, snapping
/// to the nearest screen edge, fading to a low-prominence idle state when untouched.
///
/// Geometry and timings come from `design/mobile-sdk-qa.html`'s `.fab` rules — 52 pt, the ±26/±4
/// edge offsets, and idle at 45% opacity. `FloatingButtonGeometry` holds the arithmetic separately
/// so the snapping rule is testable without a screen; the rest of this file is UIKit plumbing.
final class OverlayFloatingButton: UIView {

    static let size: CGFloat = 52
    /// How long an untouched FAB stays prominent. The design's `setTimeout(fabGoIdle, 3000)`.
    static let idleDelay: TimeInterval = 3
    /// `.fab.idle { opacity: 0.45 }`.
    static let idleOpacity: CGFloat = 0.45

    /// **Android's gesture model since `b605817` (ios-100; the 2026-09-23 Decision).** A tap
    /// toggles the speed dial and fires on lift, with no wait: there is no double-tap left to wait
    /// for. It was the dashboard (ios-034), and ios-036's double-tap is gone. Pause/resume moved
    /// to the long-press, and the screenshot moved into the dial.
    var onTap: (() -> Void)?

    /// Held for `longPressDelay`: toggles capture pause/resume without opening anything. It fires
    /// while the finger is still down, as Android's does on `ACTION_DOWN`'s timer. It took a
    /// screenshot until ios-100 (ios-062), and that is now the dial's first item.
    var onLongPress: (() -> Void)?

    /// A drag moves the dial's anchor, so the controller closes the dial when one starts.
    var onDragBegan: (() -> Void)?

    /// While the dial is open the FAB is its close control (Android morphs it to an X), and it
    /// stays awake: the idle nudge would slide it half off-screen, away from the items it anchors.
    private(set) var isDialOpen = false

    private let glow = CALayer()
    private let pulseRing = CAShapeLayer()
    private let inner = UIView()
    private let highlight = UIView()
    private let glyph = UIImageView()
    /// The recording's `mm:ss`, on the red disc (ios-082, Android's `TEST_LAB_FAB_TIME_TAG`).
    private let clock = UILabel()
    /// While a stopped recording is compiled (Android's stopping spinner).
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var theme: OverlayTheme

    /// How long the manual recording has run, or `nil` when none is (ios-082).
    private(set) var recordingElapsed: TimeInterval?
    private(set) var isStopping = false
    /// The ring's current period, so a clock tick does not restart its animation.
    private var ringPeriod: TimeInterval?

    /// Android's `aba3b07`: recording pulses at 1 s, faster than the 2.5 s capture shimmer, so the
    /// urgency reads at a glance beyond the red.
    static let recordingPulse: TimeInterval = 1
    static let capturePulse: TimeInterval = 2.5
    private var idleTimer: Timer?

    /// `.fab-inner`'s state pair — capturing (pulsing, accent) vs paused (muted, no pulse).
    /// FR-050b requires the paused state to be visible; the FAB is the one element on screen
    /// whenever the sheet is closed, so it is where that visibility has to live.
    private(set) var isPaused = false

    /// Which edge the button is resting against. Kept so a drag that ends mid-screen still snaps
    /// somewhere definite, and so the idle nudge knows which way is off-screen.
    private(set) var edge: FloatingButtonGeometry.Edge = .right

    /// Where the button sits, in its parent's coordinates. Persisted across a theme change or a
    /// rotation, because a tester who put the button somewhere meant it.
    private var centerYRatio: CGFloat = 0.5

    init(theme: OverlayTheme) {
        self.theme = theme
        super.init(frame: CGRect(x: 0, y: 0, width: Self.size, height: Self.size))
        build()
        apply(theme: theme)
        scheduleIdle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    deinit { idleTimer?.invalidate() }

    // MARK: - Building

    private func build() {
        layer.cornerRadius = Self.size / 2
        layer.borderWidth = 1
        layer.shadowOpacity = 1
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)
        isAccessibilityElement = true
        accessibilityTraits = .button

        // `.fab`'s accent glow (`0 0 20px var(--accent-dim)`) — a second layer, because a
        // `UIView` has exactly one `layer.shadow*` and that one is already the neutral drop
        // shadow the design also draws underneath it.
        glow.frame = bounds
        glow.shadowOffset = .zero
        layer.insertSublayer(glow, at: 0)

        // `.fab-ring`, animated in `applyCaptureState`. **The FAB's own size** (ios-082, Android's
        // `aba3b07`): a 52 pt ring stroking the button and growing outward from it. It is a layer
        // of the button, so it follows every drag and snap, and it is never clipped by the edge.
        pulseRing.frame = bounds
        pulseRing.path = UIBezierPath(ovalIn: CGRect(origin: .zero, size: bounds.size)).cgPath
        pulseRing.fillColor = UIColor.clear.cgColor
        pulseRing.lineWidth = 2
        pulseRing.opacity = 0
        layer.addSublayer(pulseRing)

        inner.frame = CGRect(x: 12, y: 12, width: 28, height: 28)
        inner.layer.cornerRadius = 14
        inner.isUserInteractionEnabled = false
        addSubview(inner)

        glyph.frame = inner.bounds.insetBy(dx: 6, dy: 6)
        glyph.contentMode = .scaleAspectFit
        glyph.image = OverlayGlyph.bug.image(size: CGSize(width: 16, height: 16))
        inner.addSubview(glyph)

        // `.fab-inner::after` — a fixed highlight, not theme- or state-dependent.
        highlight.frame = CGRect(x: 4, y: 4, width: 8, height: 8)
        highlight.layer.cornerRadius = 4
        highlight.backgroundColor = UIColor.white.withAlphaComponent(0.3)
        highlight.isUserInteractionEnabled = false
        inner.addSubview(highlight)

        clock.font = .overlayMono(ofSize: 11, weight: .bold)
        clock.textColor = .white
        clock.textAlignment = .center
        clock.isHidden = true
        clock.isUserInteractionEnabled = false
        addSubview(clock)
        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.isUserInteractionEnabled = false
        addSubview(spinner)

        // No gesture recognizers here at all — see `touchesBegan`/`touchesMoved`/`touchesEnded`
        // below for why (ios-033).
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.surfaceRaised.uiColor
        layer.borderColor = theme.borderHigh.uiColor.cgColor
        layer.shadowColor = UIColor.black.cgColor
        glow.shadowColor = theme.accent.uiColor.cgColor
        glow.shadowOpacity = 0.5
        glow.shadowRadius = 20
        glow.cornerRadius = Self.size / 2
        glow.frame = bounds
        glow.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
        glyph.tintColor = theme.textOnAccent.uiColor
        applyGlyph()
        applyCaptureState()
    }

    // MARK: - The speed dial (ios-100)

    func setDialOpen(_ open: Bool) {
        guard open != isDialOpen else { return }
        isDialOpen = open
        applyGlyph()
        applyCaptureState()
        if open {
            idleTimer?.invalidate()
            setIdle(false)
        } else {
            scheduleIdle()
        }
    }

    private func applyGlyph() {
        glyph.image = (isDialOpen ? OverlayGlyph.close : OverlayGlyph.bug)
            .image(size: CGSize(width: 16, height: 16))?
            .withRenderingMode(.alwaysTemplate)
        // While the dial is open the FAB is only its X (Android hides the clock then too).
        let recordingLook = showsRecordingLook
        inner.frame = recordingLook
            ? CGRect(x: 4, y: 4, width: 44, height: 44)
            : CGRect(x: 12, y: 12, width: 28, height: 28)
        inner.layer.cornerRadius = inner.frame.width / 2
        glyph.frame = CGRect(x: 6, y: 6, width: 16, height: 16)
        glyph.isHidden = recordingLook
        // Open, the FAB is only the dial's close control: Android's `setMainFabAsClose`, a plain
        // circle like the items with a dark X, no accent disc and no gloss (ios-140).
        highlight.isHidden = recordingLook || isDialOpen
        glyph.tintColor = (isDialOpen ? theme.foreground : theme.textOnAccent).uiColor
        clock.frame = inner.frame
        clock.isHidden = !recordingLook || isStopping
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        if recordingLook && isStopping { spinner.startAnimating() } else { spinner.stopAnimating() }

        if isDialOpen {
            accessibilityLabel = "Close quick actions"
        } else if isStopping {
            accessibilityLabel = "Saving the recording"
        } else if let elapsed = recordingElapsed {
            accessibilityLabel = "Recording, \(OverlayFloatingButton.clockText(elapsed)). Tap to stop"
        } else {
            accessibilityLabel = "Test Lab quick actions"
        }
    }

    private var showsRecordingLook: Bool {
        (recordingElapsed != nil || isStopping) && !isDialOpen
    }

    // MARK: - Manual recording (ios-082)

    /// `nil` ends the recording look. Called on every clock tick while recording; only a change of
    /// mode touches the ring's animation.
    func setRecording(elapsed: TimeInterval?) {
        recordingElapsed = elapsed
        clock.text = elapsed.map(OverlayFloatingButton.clockText)
        if elapsed != nil {
            idleTimer?.invalidate()
            setIdle(false)
        } else if !isStopping {
            scheduleIdle()
        }
        applyGlyph()
        applyCaptureState()
    }

    func setStopping(_ stopping: Bool) {
        isStopping = stopping
        applyGlyph()
        applyCaptureState()
    }

    /// `mm:ss`, Android's `formatRecClock`.
    static func clockText(_ elapsed: TimeInterval) -> String {
        let seconds = Int(max(0, elapsed))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Capturing / paused state

    /// `.fab.paused .fab-inner { background: var(--muted) }` and the ring's animation stops —
    /// FR-050b requires the paused state be visible, never merely absent.
    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        applyCaptureState()
    }

    private func applyCaptureState() {
        let recording = recordingElapsed != nil || isStopping
        backgroundColor = (isDialOpen ? theme.surface : theme.surfaceRaised).uiColor
        inner.backgroundColor = isDialOpen ? .clear : (
            showsRecordingLook ? theme.danger : (isPaused ? theme.muted : theme.accent)
        ).uiColor
        pulseRing.strokeColor = (recording ? theme.danger : theme.accent).uiColor.cgColor
        // Recording pulses even while capture is paused: a recording is running either way. The
        // ring is off while the dial is open, as Android's is ("no ripple while the menu is open").
        let period: TimeInterval? = isDialOpen ? nil : recording
            ? OverlayFloatingButton.recordingPulse
            : (isPaused ? nil : OverlayFloatingButton.capturePulse)
        guard period != ringPeriod || (period != nil && pulseRing.animation(forKey: "pulse") == nil)
        else { return }
        ringPeriod = period
        if let period = period {
            startPulseAnimation(duration: period)
        } else {
            pulseRing.removeAllAnimations()
            pulseRing.opacity = 0
        }
    }

    /// `.fab-ring` — `fabPulse` scaling 1 → 1.55 with opacity decaying 0.8 → 0, looping: 2.5 s
    /// while capturing, 1 s while recording.
    private func startPulseAnimation(duration: TimeInterval) {
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1.0
        scale.toValue = 1.55
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.8
        fade.toValue = 0.0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = duration
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        pulseRing.opacity = 1
        pulseRing.add(group, forKey: "pulse")
    }

    // MARK: - Placement

    /// Positions the button against its resting edge for the given container size.
    func layout(in bounds: CGRect, safeArea: OverlayInsets, animated: Bool) {
        let frame = FloatingButtonGeometry.restingFrame(
            edge: edge,
            centerYRatio: centerYRatio,
            in: bounds,
            safeArea: safeArea,
            size: Self.size
        )
        let apply = {
            // `frame` is documented as undefined while `transform` is non-identity (which it is
            // whenever the button is idle-faded) — UIKit back-solves `center` against the *old*
            // transform, then the next line's new transform compounds onto that wrong centre.
            // Every `viewDidLayoutSubviews` pass while idle (theme toggle, capture pause,
            // rotation, the sheet dragging) drifted the resting position further from where
            // `FloatingButtonGeometry` actually put it. Reset first, exactly like
            // `touchesMoved` already does before touching `center` (ios-029).
            self.transform = .identity
            self.frame = frame
            self.transform = self.idleTransform
        }
        if animated {
            UIView.animate(
                withDuration: OverlayMotion.move, delay: 0,
                options: [.curveEaseOut], animations: apply
            )
        } else {
            apply()
        }
    }

    /// The design nudges the button partly off-screen when idle (`translateX(±26px)`) and mostly
    /// back on when awake (`±4px`) — so a resting FAB is unmistakably not part of the host UI.
    private var idleTransform: CGAffineTransform {
        let offset = FloatingButtonGeometry.restOffset(edge: edge, isIdle: isIdle)
        return CGAffineTransform(translationX: offset, y: 0)
    }

    // MARK: - Idle state

    private(set) var isIdle = false

    private func scheduleIdle() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(
            withTimeInterval: Self.idleDelay, repeats: false
        ) { [weak self] _ in
            guard self?.isDialOpen == false else { return }
            self?.setIdle(true)
        }
    }

    func wakeUp() {
        setIdle(false)
        scheduleIdle()
    }

    private func setIdle(_ idle: Bool) {
        guard idle != isIdle else { return }
        isIdle = idle
        UIView.animate(withDuration: OverlayMotion.surface) {
            self.alpha = idle ? Self.idleOpacity : 1
            self.transform = self.idleTransform
        }
    }

    // MARK: - Interaction (ios-033)

    /// Tap-vs-drag slop, matching Android's `ViewConfiguration.scaledTouchSlop` role (its FAB is
    /// `QaOverlayHost.kt`'s single `OnTouch` state machine — see the comment below for why this
    /// file now follows the same shape instead of layering gesture recognizers).
    private static let touchSlop: CGFloat = 10

    /// Where the touch started, only needed to decide *when* slop is crossed (tap vs. drag).
    /// Once dragging, position tracking needs nothing more than the touch's current location.
    private var touchStart: CGPoint?
    private(set) var isDragging = false

    /// Android's `LONG_PRESS_TIMEOUT_MS` (`QaOverlayHost.kt`), matched exactly: same gesture, same
    /// product.
    private static let longPressDelay: TimeInterval = 0.5
    private var pendingLongPress: DispatchWorkItem?
    /// Set when the long press has already fired, so the finger lifting afterwards is not *also*
    /// read as a tap that opens the sheet — Android's `isLongPressed` flag, same job.
    private var didFireLongPress = false

    /// **Raw touch handling, not `UIGestureRecognizer`.** Two prior fixes here (ios-029's
    /// frame/transform ordering, ios-032's missing `shouldRecognizeSimultaneouslyWith` delegate)
    /// did not resolve a still-reported "can't drag the FAB". Comparing against the Android SDK's
    /// FAB (`QaOverlayHost.kt`) found a structural difference neither prior fix touched: Android
    /// drives tap, drag *and* idle-wake from **one** `View.OnTouchListener` state machine — there
    /// is nothing for two recognizers to disagree about, because there is only ever one. iOS still
    /// had `UITapGestureRecognizer` and `UIPanGestureRecognizer` as two independently-arbitrated
    /// objects, `shouldRecognizeSimultaneouslyWith` notwithstanding — that delegate method answers
    /// "may both recognize", not "will UIKit's internal touch-ownership handoff between them be
    /// glitch-free on every device and OS version". Removing the second object removes the
    /// question rather than answering it. This mirrors Android's `ACTION_DOWN/MOVE/UP/CANCEL`
    /// branches exactly, slop constant included.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard let touch = touches.first, let container = superview else { return }
        touchStart = touch.location(in: container)
        beginPress()
    }

    /// The three steps a press begins with, in one place so the test seam runs *this* rather than
    /// a copy of it — `UITouch` cannot be constructed from outside a live touch session (see
    /// `simulateDragEndForTesting`), so a seam that reimplements the handler proves only itself.
    private func beginPress() {
        wakeUp()
        isDragging = false
        didFireLongPress = false
        scheduleLongPress()
    }

    /// A scheduled work item rather than a `UILongPressGestureRecognizer`: **this view owns its
    /// touches outright** (ios-033), and reintroducing a recognizer would reintroduce exactly the
    /// arbitration this file removed to make dragging reliable. Android reaches the same shape
    /// from the other direction — a `Runnable` posted on `ACTION_DOWN` and removed on move or up.
    private func scheduleLongPress() {
        pendingLongPress?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.pendingLongPress != nil, !self.isDragging else { return }
            self.pendingLongPress = nil
            self.didFireLongPress = true
            // The press has no visible result on this screen — the capture lands in a library the
            // tester is not looking at — so the haptic is the confirmation, not decoration.
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self.onLongPress?()
        }
        pendingLongPress = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.longPressDelay, execute: work)
    }

    private func cancelLongPress() {
        pendingLongPress?.cancel()
        pendingLongPress = nil
    }

    /// **`center = location(in:)`, directly — no delta from a stored origin.** Matches a proven,
    /// shipped reference: MyPoin's own floating "Games" button
    /// (`Modules/Home/Main/Views/MainViewController.swift`'s `handler(gesture:)`) does exactly
    /// this — `draggedView?.center = gesture.location(in: self.view)` on every callback, nothing
    /// else. The delta/origin arithmetic this replaced (ios-033) was itself extra state that could
    /// go stale, which is the exact family of bug ios-029 already found once in this file. Setting
    /// `center` straight from the touch's current location cannot drift: there is no "remembered
    /// starting point" for reality to disagree with.
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        guard let touch = touches.first, let container = superview, let start = touchStart else {
            return
        }
        let location = touch.location(in: container)

        if !isDragging {
            let dx = location.x - start.x
            let dy = location.y - start.y
            guard abs(dx) > Self.touchSlop || abs(dy) > Self.touchSlop else { return }
            beginDrag()
        }

        center = location
    }

    /// Past the slop this is a drag, not a press being held.
    ///
    /// **No `cancelLongPress()` here, deliberately.** Android removes its runnable in this branch;
    /// the equivalent call was written and then removed, because break-testing showed it could not
    /// change any outcome — the scheduled item's own `!isDragging` guard already declines to fire,
    /// and that guard is needed regardless since a drag can begin *after* the item is queued to
    /// run. Two mechanisms for one rule means a break to either leaves the behaviour intact and
    /// the tests green, which is how a guard rots unnoticed (the ios-046 lesson).
    private func beginDrag() {
        isDragging = true
        onDragBegan?()
        // Cleared so the button tracks the finger exactly; the resting nudge is reapplied on
        // release.
        transform = .identity
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        defer { touchStart = nil; isDragging = false }

        if isDragging, let container = superview {
            cancelLongPress()
            didFireLongPress = false
            settle(in: container)
        } else {
            endPressWithoutDrag()
        }
    }

    /// A finger lifting after a press that never became a drag. **A press that already took a
    /// screenshot is finished** — letting the lift fall through to `handleCompletedTap` would open
    /// the sheet on top of the host app the tester just captured.
    private func endPressWithoutDrag() {
        cancelLongPress()
        let fired = didFireLongPress
        didFireLongPress = false
        guard !fired else { return }
        handleCompletedTap()
    }

    /// A completed tap. Immediate, because nothing can follow it any more (ios-100 removed the
    /// double-tap, and with it the 180 ms wait every single tap used to pay).
    private func handleCompletedTap() {
        onTap?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        defer { touchStart = nil; isDragging = false; didFireLongPress = false }
        cancelLongPress()
        // A cancelled touch is not a tap — the system took it away, the tester did not complete
        // one — but a drag already in progress still needs to land somewhere rather than freeze
        // mid-air, exactly as `.cancelled` is handled below.
        guard isDragging, let container = superview else { return }
        settle(in: container)
    }

    private func settle(in container: UIView) {
        let safeArea = OverlayInsets(container.safeAreaInsets)
        edge = FloatingButtonGeometry.nearestEdge(toCenterX: center.x, in: container.bounds)
        centerYRatio = FloatingButtonGeometry.centerYRatio(
            forCenterY: center.y, in: container.bounds, safeArea: safeArea, size: Self.size
        )
        layout(in: container.bounds, safeArea: safeArea, animated: true)
    }

    // MARK: - Test seams

    /// Forces the idle-faded state without waiting on the real 3s timer (ios-029's regression
    /// test needs a non-identity `transform` in place before re-triggering `layout(in:...)`).
    func simulateIdleForTesting() { setIdle(true) }

    /// The completed-tap half of `touchesEnded` — exactly what a real tap reaching `.ended` with
    /// `isDragging == false` triggers, without needing a live touch session for that part either.
    func simulateTapForTesting() { handleCompletedTap() }

    var glyphImageForTesting: UIImage? { glyph.image }
    /// ios-082 — what the recording look shows, and the ring's animation as Core Animation has it.
    var clockTextForTesting: String? { clock.isHidden ? nil : clock.text }
    var isSpinnerVisibleForTesting: Bool { spinner.isAnimating }
    var innerColorForTesting: UIColor? { inner.backgroundColor }
    var ringFrameForTesting: CGRect { pulseRing.frame }
    var ringStrokeForTesting: CGColor? { pulseRing.strokeColor }
    var ringAnimationDurationForTesting: TimeInterval? { pulseRing.animation(forKey: "pulse")?.duration }

    /// Exercises the same release-time settle logic `touchesEnded`/`touchesCancelled` call —
    /// `UITouch` cannot be constructed or faked from outside a live touch session at all (unlike a
    /// `UIGestureRecognizer`'s `state`/`translation`, there is no settable equivalent), so this
    /// moves the button directly to `point` and calls the same private `settle(in:)` a real drag's
    /// release would, rather than trying to simulate `touchesMoved`'s finger-tracking too.
    /// The long-press path (ios-062), driven through the same private steps the touch handlers
    /// use: hold, then either lift or start dragging. What is *not* exercised is UIKit's delivery
    /// of the touches themselves — no seam can be, for the reason below.
    func simulatePressAndHoldForTesting() { beginPress() }
    func simulateTouchUpForTesting() { endPressWithoutDrag() }
    func simulateDragBeganForTesting() { beginDrag() }
    var didFireLongPressForTesting: Bool { didFireLongPress }

    func simulateDragEndForTesting(at point: CGPoint, in container: UIView) {
        transform = .identity
        center = point
        settle(in: container)
    }
}

#endif

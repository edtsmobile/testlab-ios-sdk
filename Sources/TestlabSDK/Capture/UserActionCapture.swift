import CoreGraphics
import Foundation

#if canImport(UIKit)
import ObjectiveC.runtime
import UIKit
#endif

/// User-action detection (FR-039, FR-039h, R14) — the UIKit half.
///
/// Captures at the **window event-dispatch boundary**, by swizzling `UIWindow.sendEvent(_:)`.
/// Every touch in the app passes through it, and it is the only layer where SwiftUI and UIKit
/// touches look identical — SwiftUI renders into a UIKit hosting view, so its touches traverse
/// the same window dispatch. That is what makes FR-049's dual-host parity one implementation
/// instead of two (`CONSTITUTION.md`, R14). Swizzling individual `UIControl` targets was rejected:
/// it misses SwiftUI entirely, and misses gestures.
///
/// There is deliberately **no host-facing API** to declare or label an action (FR-039f), and
/// nothing here requires a host-app change beyond adding the SDK (FR-039h).
///
/// ## What runs where
///
/// `sendEvent` is the main thread, in the host's input path, so the main-thread half is kept to:
/// hit-test once per gesture, remember a point and a timestamp, and — at the end of a gesture —
/// claim the action id. Classification, label derivation and recording happen on `captureQueue`
/// (FR-029, SC-017). The claim must stay on the main thread; see `CurrentActionTracker`.
///
/// ## The overlay is excluded (ios-008)
///
/// Touches in the SDK's own `UIWindow` are not host user actions — they are the tester driving
/// the SDK. `observe(_:in:)` drops them via `OverlayWindow.isOverlayWindow(_:)`, the same
/// predicate FR-046 uses to keep the overlay out of screenshots.
enum UserActionCapture {

    /// Everything after the main-thread snapshot happens here. Serial, so actions are recorded in
    /// the order they were performed.
    static let captureQueue = DispatchQueue(label: "com.testlabsdk.capture.user-actions")

    private static let lock = NSLock()
    private static var tracker: CurrentActionTracker?

    /// The installed attribution source, or `nil` before `start`. Exposed for tests.
    static var attributionTracker: CurrentActionTracker? {
        lock.lock()
        defer { lock.unlock() }
        return tracker
    }

    /// Idempotent, like `TestlabSDK.start` itself.
    static func install() {
        lock.lock()
        if tracker != nil {
            lock.unlock()
            return
        }
        let newTracker = CurrentActionTracker()
        tracker = newTracker
        // Weak on the core's side: this enum owns the strong reference.
        TestlabSDKCore.shared.actionAttributionSource = newTracker
        lock.unlock()

        #if canImport(UIKit)
        swizzleSendEventIfNeeded()
        observeLifecycle()
        record(lifecycle: .appLaunch, with: newTracker)
        #endif
    }

    static func uninstall() {
        lock.lock()
        let installed = tracker
        tracker = nil
        lock.unlock()

        guard installed != nil else { return }
        TestlabSDKCore.shared.actionAttributionSource = nil

        #if canImport(UIKit)
        stopObservingLifecycle()
        clearInFlightTouches()
        // The `sendEvent` swizzle is never undone — same reasoning as `TrafficCapture`'s
        // configuration swizzle: un-swizzling is only safe if nothing else swizzled the same
        // method in between, and getting it wrong corrupts the host's event delivery. With no
        // tracker installed, `observe(_:in:)` returns immediately and captures nothing.
        #endif
    }
}

#if canImport(UIKit)

// MARK: - Event observation

extension UserActionCapture {

    /// How far up the view hierarchy to look for something labelable. A tap often lands on a
    /// decorative subview — an image inside a cell, a background inside a SwiftUI row — whose own
    /// accessibility information is empty while its parent's is exactly right. Bounded because an
    /// unbounded walk ends at the window, whose label describes nothing the tester touched.
    static let ancestorSearchDepth = 4

    /// One touch, in flight. Main-thread only — `sendEvent` is the only writer.
    private struct InFlightTouch {
        let startedAt: Date
        let start: CGPoint
        /// The point furthest from `start` seen so far, and its distance.
        ///
        /// Tracked across `.moved` rather than read at the end, because a touch a scroll view
        /// steals is **cancelled** at wherever the finger happened to be — often back near where
        /// it started. The furthest point is what the gesture actually was.
        var farthest: CGPoint
        var maxDistance: CGFloat
        let target: UserActionTarget
    }

    private static var inFlight: [ObjectIdentifier: InFlightTouch] = [:]

    static func clearInFlightTouches() {
        if Thread.isMainThread {
            inFlight.removeAll()
        } else {
            DispatchQueue.main.sync { inFlight.removeAll() }
        }
    }

    /// Called from the swizzled `sendEvent`, **before** the event reaches the host.
    ///
    /// Does nothing but unpack UIKit's types and hit-test, so that the sequencing underneath is
    /// reachable from a test: a `UIEvent` cannot be constructed, and leaving the whole gesture
    /// pipeline behind one would mean the core of this feature had no test at all.
    /// Whether a window's touches belong to the host app rather than to the SDK's own UI.
    ///
    /// Touches in the overlay are the tester driving the SDK (ios-008). Recording them would put
    /// "tapped Close" in the same stream as the host's actions and — worse — make the overlay the
    /// *current action*, so traffic the host started while the sheet was open would be attributed
    /// to the tester opening it (FR-039a).
    ///
    /// A named predicate rather than an inline `guard` because `observe` cannot be driven from a
    /// test: `UIEvent` has no constructible form, which is why ios-006 split `track` out in the
    /// first place. This is the part worth asserting on.
    static func shouldIgnoreTouches(in window: UIWindow) -> Bool {
        // `SDKWindows`, not `OverlayWindow`: capture must not depend on the overlay layer above
        // it. See `SDKOwnedWindow.swift`.
        SDKWindows.isOwnedBySDK(window)
    }

    fileprivate static func observe(_ event: UIEvent, in window: UIWindow) {
        guard let tracker = attributionTracker else { return }
        guard !shouldIgnoreTouches(in: window) else { return }
        // `allTouches` is nil for anything that is not a touch event (motion, remote control).
        guard event.type == .touches, let touches = event.allTouches else { return }

        for touch in touches {
            let point = touch.location(in: window)
            track(
                touch: ObjectIdentifier(touch),
                phase: touch.phase,
                at: point,
                tracker: tracker,
                // Evaluated only on `.began`: hit-testing every `.moved` would put a hierarchy
                // search on the main thread for every frame of a drag.
                target: { target(for: window.hitTest(point, with: event), at: point, in: window) }
            )
        }
    }

    /// One touch's progress through its gesture. Main-thread only — `inFlight` has no lock
    /// because `sendEvent` is its only writer.
    static func track(
        touch key: ObjectIdentifier,
        phase: UITouch.Phase,
        at point: CGPoint,
        tracker: CurrentActionTracker,
        target: () -> UserActionTarget
    ) {
        switch phase {
        case .began:
            inFlight[key] = InFlightTouch(
                startedAt: Date(),
                start: point,
                farthest: point,
                maxDistance: 0,
                target: target()
            )

        case .moved:
            guard var state = inFlight[key] else { return }
            let dx = point.x - state.start.x
            let dy = point.y - state.start.y
            let distance = (dx * dx + dy * dy).squareRoot()
            guard distance > state.maxDistance else { return }
            state.maxDistance = distance
            state.farthest = point
            inFlight[key] = state

        case .ended, .cancelled:
            guard let state = inFlight.removeValue(forKey: key) else { return }
            finish(state, at: point, cancelled: phase == .cancelled, tracker: tracker)

        default:
            return
        }
    }

    /// The end of one gesture. Claims the action synchronously, then hands the rest off.
    private static func finish(
        _ state: InFlightTouch,
        at endPoint: CGPoint,
        cancelled: Bool,
        tracker: CurrentActionTracker
    ) {
        let endedAt = Date()
        // Synchronous and on the main thread on purpose: the host's own handler for this touch
        // runs a moment from now on this same thread, and a request it fires must already see
        // this action (FR-039a).
        let actionId = tracker.beginAction(at: endedAt)

        // The furthest point the finger reached, not where it was released — see `farthest`.
        let end = state.maxDistance > 0 ? state.farthest : endPoint
        let sequence = GestureClassifier.TouchSequence(
            start: state.start,
            end: end,
            duration: endedAt.timeIntervalSince(state.startedAt)
        )
        let target = state.target

        captureQueue.async {
            let outcome = GestureClassifier.classify(
                sequence,
                isInsideScrollingContainer: target.isInsideScrollingContainer,
                wasCancelled: cancelled
            )
            tracker.completeAction(
                id: actionId,
                at: endedAt,
                type: outcome.type,
                direction: outcome.direction,
                target: target
            )
        }
    }
}

// MARK: - Target description

extension UserActionCapture {

    /// Builds the UIKit-free snapshot the rest of the pipeline works from. Main thread only.
    ///
    /// **FR-039g lives here.** For a secure entry, the only thing recorded is the identifier and
    /// the position — no accessibility label, no placeholder, nothing derived from the view's
    /// text. That the action occurred is captured; nothing about what was typed can be.
    static func target(for view: UIView?, at point: CGPoint, in window: UIWindow?) -> UserActionTarget {
        let screen = screenContext(for: window ?? view?.window)
        let secure = isSecureEntry(view)

        var target = UserActionTarget(
            point: point,
            isSecureEntry: secure,
            isInsideScrollingContainer: isInsideScrollingContainer(view),
            screenContext: screen
        )

        var candidate = view
        var depth = 0
        while let current = candidate, depth < ancestorSearchDepth {
            if !secure {
                if target.accessibilityLabel == nil {
                    target.accessibilityLabel = current.accessibilityLabel
                }
                if target.visibleText == nil {
                    target.visibleText = visibleText(of: current)
                }
            }
            if target.identifier == nil {
                target.identifier = current.accessibilityIdentifier
            }
            // The best source FR-039i allows; nothing an ancestor could offer beats it.
            if target.accessibilityLabel != nil { break }

            candidate = current.superview
            depth += 1
        }

        // The accessibility *element* tree is deliberately not consulted here — a view that
        // publishes its contents as elements rather than subviews looks empty to the walk above.
        // Tried and measured at ios-006: `UIAccessibilityElement.accessibilityFrame` stays
        // `.zero` until an assistive technology resolves it, so there is no frame to hit-test a
        // touch against and the only alternative is labelling every touch in a container with its
        // first element. See the dated Decision in `CONSTITUTION.md` before trying again.

        // A structural last resort before positional. `SubmitButton` tells a tester more than a
        // coordinate does, and it is the view's type — never its contents.
        if target.identifier == nil, let view = view {
            target.identifier = structuralIdentifier(for: view)
        }
        return target
    }

    /// The view's type name, or `nil` when that name would be worse than a coordinate.
    ///
    /// Private UIKit types are rejected: `_UIHostingView<Button<Text>>` is the answer for *every*
    /// tap in a SwiftUI host, so using it would give a screenful of controls one identical label
    /// and report `label_source = identifier`, claiming a confidence the SDK does not have. The
    /// positional fallback at least distinguishes two taps, and `positional` is the honest source.
    private static func structuralIdentifier(for view: UIView) -> String? {
        let name = String(describing: type(of: view))
        let base = name.components(separatedBy: "<").first ?? name
        return base.hasPrefix("_") ? nil : base
    }

    /// Text a person can see on screen — never text a person **typed**.
    ///
    /// `UITextField.text` and `UITextView.text` are absent by design. FR-039g only forbids
    /// recording secure-field content, but promoting any field's typed content into a label would
    /// put a search term, an email address or a card number into a record whose entire premise is
    /// that it carries none. A placeholder is a string the developer wrote, so it is safe.
    private static func visibleText(of view: UIView) -> String? {
        if let button = view as? UIButton { return button.currentTitle }
        if let label = view as? UILabel { return label.text }
        if let field = view as? UITextField { return field.placeholder }
        return nil
    }

    private static func isSecureEntry(_ view: UIView?) -> Bool {
        if let field = view as? UITextField { return field.isSecureTextEntry }
        if let textView = view as? UITextView { return textView.isSecureTextEntry }
        return false
    }

    /// `UITableView` and `UICollectionView` are both `UIScrollView`s, so they are covered.
    private static func isInsideScrollingContainer(_ view: UIView?) -> Bool {
        var candidate = view
        while let current = candidate {
            if current is UIScrollView { return true }
            candidate = current.superview
        }
        return false
    }

    /// The screen an action happened on — the top-most view controller's type name.
    ///
    /// For a SwiftUI host this is the hosting controller, and its generic parameters are dropped:
    /// `UIHostingController<ModifiedContent<AnyView, …>>` is a type signature, not a screen name,
    /// and it fills a phone-width row on its own. That the SDK cannot name a SwiftUI screen more
    /// precisely than its host controller is a real limit of detecting without host cooperation
    /// (FR-039f) — the accepted consequence `spec.md` records.
    /// The screen the host is currently showing. Shared with screenshot capture (ios-012) so a
    /// capture and the actions around it name the same screen.
    static func currentScreenContext() -> String {
        screenContext(for: activeWindow())
    }

    static func screenContext(for window: UIWindow?) -> String {
        guard let root = window?.rootViewController else {
            return UserActionTarget.unknownScreenContext
        }
        let name = String(describing: type(of: topMost(from: root)))
        return name.components(separatedBy: "<").first ?? name
    }

    private static func topMost(from controller: UIViewController) -> UIViewController {
        if let presented = controller.presentedViewController {
            return topMost(from: presented)
        }
        if let navigation = controller as? UINavigationController,
           let top = navigation.topViewController {
            return topMost(from: top)
        }
        if let tabs = controller as? UITabBarController,
           let selected = tabs.selectedViewController {
            return topMost(from: selected)
        }
        return controller
    }

    /// The window to attribute a non-touch action (lifecycle, text input) to.
    ///
    /// Scenes first, then the app delegate's window — which is how a host still pinned at the
    /// iOS 13 floor without a scene manifest is built, and the reason `UIApplication.windows` is
    /// not used: it is deprecated from iOS 15 and would warn on every build.
    static func activeWindow() -> UIWindow? {
        let sceneWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        return sceneWindow ?? (UIApplication.shared.delegate?.window ?? nil)
    }
}

// MARK: - Lifecycle and text input

extension UserActionCapture {

    private static var observerTokens: [NSObjectProtocol] = []

    fileprivate static func observeLifecycle() {
        let center = NotificationCenter.default

        // `willEnterForeground`, not `didBecomeActive`: the latter also fires immediately after a
        // cold launch, which would record every launch as a launch *and* a foreground.
        var tokens: [NSObjectProtocol] = [
            center.addObserver(
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
            ) { _ in withTracker { record(lifecycle: .foreground, with: $0) } },
            center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
            ) { _ in withTracker { record(lifecycle: .background, with: $0) } }
        ]

        // Text input is detected here rather than at `sendEvent`, because keystrokes never reach
        // the host's window: the keyboard lives in another process's window entirely. One action
        // per editing session, not per keystroke — a tester reading the grouped view wants "typed
        // into Password", not forty entries.
        for name in [
            UITextField.textDidBeginEditingNotification,
            UITextView.textDidBeginEditingNotification
        ] {
            tokens.append(
                center.addObserver(forName: name, object: nil, queue: nil) { notification in
                    withTracker { recordTextInput(from: notification, with: $0) }
                }
            )
        }

        observerTokens = tokens
    }

    fileprivate static func stopObservingLifecycle() {
        let center = NotificationCenter.default
        observerTokens.forEach { center.removeObserver($0) }
        observerTokens = []
    }

    private static func withTracker(_ body: (CurrentActionTracker) -> Void) {
        guard let tracker = attributionTracker else { return }
        body(tracker)
    }

    /// Lifecycle actions have no view, so FR-039i's first three sources do not exist for them.
    /// `label_source = .identifier` is the honest answer: the label is an SDK-derived name, not
    /// something read off the screen — which is exactly what that field is on the wire to say.
    fileprivate static func record(
        lifecycle type: UserAction.ActionType,
        with tracker: CurrentActionTracker
    ) {
        let occurredAt = Date()
        let actionId = tracker.beginAction(at: occurredAt)
        let screen = Thread.isMainThread
            ? screenContext(for: activeWindow())
            : UserActionTarget.unknownScreenContext

        captureQueue.async {
            tracker.completeAction(
                id: actionId,
                at: occurredAt,
                type: type,
                direction: nil,
                target: UserActionTarget(
                    identifier: lifecycleLabel(for: type),
                    screenContext: screen
                )
            )
        }
    }

    static func lifecycleLabel(for type: UserAction.ActionType) -> String {
        switch type {
        case .appLaunch:  return "App launch"
        case .foreground: return "App foregrounded"
        case .background: return "App backgrounded"
        default:          return type.rawValue
        }
    }

    private static func recordTextInput(
        from notification: Notification,
        with tracker: CurrentActionTracker
    ) {
        guard let view = notification.object as? UIView else { return }

        let occurredAt = Date()
        let actionId = tracker.beginAction(at: occurredAt)
        let point = view.superview?.convert(view.center, to: view.window) ?? view.center
        let target = target(for: view, at: point, in: view.window)

        captureQueue.async {
            tracker.completeAction(
                id: actionId,
                at: occurredAt,
                type: .textInput,
                direction: nil,
                target: target
            )
        }
    }
}

// MARK: - The swizzle

extension UserActionCapture {

    private static let swizzleLock = NSLock()
    private static var isSendEventSwizzled = false

    fileprivate static func swizzleSendEventIfNeeded() {
        swizzleLock.lock()
        defer { swizzleLock.unlock() }
        guard !isSendEventSwizzled else { return }

        guard let original = class_getInstanceMethod(
                UIWindow.self, #selector(UIWindow.sendEvent(_:))),
              let replacement = class_getInstanceMethod(
                UIWindow.self, #selector(UIWindow.qa_sendEvent(_:)))
        else { return }

        method_exchangeImplementations(original, replacement)
        isSendEventSwizzled = true
    }
}

extension UIWindow {

    /// After the exchange this selector carries the *original* `sendEvent`, so the trailing call
    /// is delivery to the host, not recursion.
    ///
    /// Observation happens **first**, because the hit-test has to run against the hierarchy as it
    /// was when the finger landed — dispatch can push a view controller and replace it. It is a
    /// dictionary write and, at the end of a gesture, a UUID: bounded work on a hot path.
    @objc fileprivate func qa_sendEvent(_ event: UIEvent) {
        UserActionCapture.observe(event, in: self)
        qa_sendEvent(event)
    }
}

#endif

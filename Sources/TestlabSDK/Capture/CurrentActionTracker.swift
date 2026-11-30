import Foundation

/// Holds the action that captured records are attributed to, and records the actions themselves.
///
/// This is the real `ActionAttributionSource` the seam was left for at ios-004. It is deliberately
/// UIKit-free: `UserActionCapture` decides *when* an action happened, this decides *what is
/// current*, and the causality-window rule that produces `Unattributed` (FR-039c) is testable
/// without a simulator or a touch.
///
/// ## Why claiming and recording are two calls
///
/// `beginAction` is cheap and runs on the main thread, inside `UIWindow.sendEvent`, *before* the
/// event is dispatched to the host. It has to: the host's own tap handler runs microseconds later
/// on that same thread, and any request it fires must already see this action or FR-039a's
/// "attributed to the action that started it" quietly becomes "attributed to the previous one".
/// Doing the whole thing on a background queue loses that race for exactly the fast interactions
/// SC-010 measures.
///
/// `completeAction` does everything expensive — label derivation and buffering — and runs
/// off the main thread (FR-029).
final class CurrentActionTracker: ActionAttributionSource {

    /// How long an action stays current when nothing supersedes it.
    ///
    /// **Wire-visible** (`causality_window_ms` is on every `user_action` frame) and therefore a
    /// cross-SDK value: a different number on Android is a conformance failure, same class as the
    /// 8 KB body-preview cap. The spec says "a short causality window" without a number, so this
    /// one is chosen, not derived — see the dated Decision in `CONSTITUTION.md`.
    static let defaultCausalityWindowMs = 2_000

    private let causalityWindowMs: Int
    private let now: () -> Date

    /// Guards `current`. Read from the networking thread, the stderr-reader thread and the
    /// capture queue; written from the main thread.
    private let lock = NSLock()
    private var current: (id: UUID, at: Date)?

    init(
        causalityWindowMs: Int = CurrentActionTracker.defaultCausalityWindowMs,
        now: @escaping () -> Date = Date.init
    ) {
        self.causalityWindowMs = causalityWindowMs
        self.now = now
    }

    /// The action a record starting *right now* belongs to, or `nil` for `Unattributed`.
    ///
    /// `nil` once the window has elapsed — that is what keeps a background poll fired minutes
    /// after the last tap out of that tap's group (quickstart Scenario 3 step 3). It is never a
    /// reason to drop a record.
    var currentActionId: UUID? {
        lock.lock()
        defer { lock.unlock() }
        guard let current = current else { return nil }

        let elapsedMs = now().timeIntervalSince(current.at) * 1_000
        return elapsedMs <= Double(causalityWindowMs) ? current.id : nil
    }

    /// Claims an id and makes it current immediately. Main-thread safe and main-thread intended.
    func beginAction(at instant: Date) -> UUID {
        let id = UUID()
        lock.lock()
        current = (id, instant)
        lock.unlock()
        return id
    }

    /// Builds and buffers the `UserAction`. Call off the main thread.
    ///
    /// Recorded through `CaptureIngress` like every other capture path — user actions carry no
    /// secret by construction (FR-039g is enforced before the target is ever built), but one door
    /// in is the rule, not a per-path judgement call.
    @discardableResult
    func completeAction(
        id: UUID,
        at instant: Date,
        type: UserAction.ActionType,
        direction: String?,
        target: UserActionTarget
    ) -> UserAction? {
        guard let ingress = TestlabSDKCore.shared.captureIngress else { return nil }

        let resolved = UserActionLabeler.resolve(target)
        let action = UserAction(
            actionId: id,
            deviceId: TestlabSDKCore.shared.deviceId,
            type: type,
            direction: direction,
            label: resolved.label,
            labelSource: resolved.source,
            screenContext: target.screenContext,
            occurredAt: instant,
            causalityWindowMs: causalityWindowMs
        )
        ingress.record(action)
        return action
    }

    /// Test seam: forget the current action without recording anything.
    func clearCurrentForTesting() {
        lock.lock()
        current = nil
        lock.unlock()
    }
}

import Foundation

/// The ephemeral half of the device store: API log events, app log events, and user actions.
///
/// **Live working data** (FR-035a). Ring-buffered so it is bounded, streamed to the desktop,
/// clearable from either side, and never synced to the backend.
///
/// This type is structurally incapable of reaching durable data. That separation is the point:
/// `clear` must never be able to empty a crash report or delete a capture, which is why crash
/// reports and the capture library live in `DurableStore` and take **copies** of this data
/// rather than references into it (see `LogWindow`).
final class EphemeralLogStore {

    /// Which live buffer a clear applies to. The overlay clears one tab at a time, with
    /// confirmation (FR-027b); the desktop's `clear_log` clears all three.
    ///
    /// The published `QACaptureTab`, not a second enum beside it — `TestlabSDK.clearLog(tab:)` and this
    /// take the same values by construction, so they cannot drift into disagreeing about what a
    /// tab is.
    typealias Tab = QACaptureTab

    /// Capacity for API log events and user actions.
    ///
    /// Deliberately **not** exposed on `TestlabSDKConfig`: that struct is a published contract
    /// (`sdk-public-api.md` v1.0.0) which does not list a buffer-size knob, and adding one
    /// would be a contract minor bump rather than an implementation detail. Revisit only with
    /// a contract change.
    static let defaultCapacity = 2_000

    /// Capacity for app logs — **the last 500** (ios-042).
    ///
    /// Lower than the other two on purpose. App logs are the highest-volume kind by a wide
    /// margin: `APILogEvent`s arrive a handful per request and user actions one per touch, while
    /// a single chatty `NSLog` loop, or a third-party SDK's own logging, produces hundreds a
    /// minute with no interaction at all — which is also how the *other* two buffers get pushed
    /// out of a shared budget.
    ///
    /// The cost is real and is the reason `hasOverflowed` is now on screen: at 500 a busy run
    /// wraps in minutes rather than hours, so the tester has to be told the window scrolled
    /// rather than left to read a truncated list as the whole session.
    static let defaultAppLogCapacity = 500

    private let lock = NSLock()
    private var apiEvents: RingBuffer<APILogEvent>
    private var appLogs: RingBuffer<AppLogEvent>
    private var actions: RingBuffer<UserAction>

    /// Called after anything is recorded **or cleared**. Both, deliberately: ios-007 keeps a
    /// durable mirror of the recent window for the signal crash path, and a mirror that only
    /// hears about records would keep serving data the tester had cleared (FR-035a).
    ///
    /// Invoked while the lock is held, so it must not call back into this store synchronously.
    var onChange: (() -> Void)?
    /// Which tab was just cleared (ios-045), for anything holding data that belongs to one.
    var onCleared: ((Tab) -> Void)?

    init(
        capacity: Int = EphemeralLogStore.defaultCapacity,
        appLogCapacity: Int = EphemeralLogStore.defaultAppLogCapacity
    ) {
        self.apiEvents = RingBuffer(capacity: capacity)
        self.appLogs = RingBuffer(capacity: appLogCapacity)
        self.actions = RingBuffer(capacity: capacity)
    }

    // MARK: - Recording

    func record(_ event: APILogEvent) {
        lock.lock(); defer { lock.unlock() }
        apiEvents.append(event)
        onChange?()
    }

    func record(_ event: AppLogEvent) {
        lock.lock(); defer { lock.unlock() }
        appLogs.append(event)
        onChange?()
    }

    func record(_ action: UserAction) {
        lock.lock(); defer { lock.unlock() }
        actions.append(action)
        onChange?()
    }

    // MARK: - Reading

    var apiLogEvents: [APILogEvent] {
        lock.lock(); defer { lock.unlock() }
        return apiEvents.elements
    }

    var appLogEvents: [AppLogEvent] {
        lock.lock(); defer { lock.unlock() }
        return appLogs.elements
    }

    var userActions: [UserAction] {
        lock.lock(); defer { lock.unlock() }
        return actions.elements
    }

    /// True once any buffer has wrapped — i.e. the oldest records are gone.
    var hasOverflowed: Bool {
        lock.lock(); defer { lock.unlock() }
        return apiEvents.hasOverflowed || appLogs.hasOverflowed || actions.hasOverflowed
    }

    /// Per-tab, because the inspector shows one tab at a time and a notice about the *other*
    /// tab's eviction would be describing records that are not on screen — the same units rule
    /// the counts follow (2026-08-07 Decision).
    func hasOverflowed(_ tab: Tab) -> Bool {
        lock.lock(); defer { lock.unlock() }
        switch tab {
        case .apiTraffic:  return apiEvents.hasOverflowed
        case .appLogs:     return appLogs.hasOverflowed
        case .userActions: return actions.hasOverflowed
        }
    }

    /// What the notice quotes, so the number on screen comes from the buffer rather than from a
    /// literal in a view that can drift from it.
    func capacity(of tab: Tab) -> Int {
        lock.lock(); defer { lock.unlock() }
        switch tab {
        case .apiTraffic:  return apiEvents.capacity
        case .appLogs:     return appLogs.capacity
        case .userActions: return actions.capacity
        }
    }

    // MARK: - Snapshotting

    /// A point-in-time **copy** of all three buffers.
    ///
    /// Crash reports and bug evidence embed one of these. Because it is a copy, clearing the
    /// live buffers afterwards cannot empty already-captured evidence (FR-035c, FR-038).
    func snapshot() -> LogWindow {
        lock.lock(); defer { lock.unlock() }
        return LogWindow(
            apiLogEvents: apiEvents.elements,
            appLogEvents: appLogs.elements,
            userActions: actions.elements
        )
    }

    /// The most recent `limit` records of each kind — "the activity **within a window around**
    /// the crash" (FR-038), rather than everything the buffers hold.
    ///
    /// Exists because the crash-window mirror re-serialises on a timer: copying all three full
    /// buffers once a second to keep the last few dozen records would be most of the cost for
    /// none of the value.
    func recentSnapshot(limit: Int) -> LogWindow {
        lock.lock(); defer { lock.unlock() }
        return LogWindow(
            apiLogEvents: apiEvents.elements.suffix(limit),
            appLogEvents: appLogs.elements.suffix(limit),
            userActions: actions.elements.suffix(limit)
        )
    }

    // MARK: - Clearing (FR-035a)

    /// Clears one tab. Both the SDK and the desktop may call this.
    func clear(_ tab: Tab) {
        lock.lock()
        switch tab {
        case .apiTraffic:  apiEvents.removeAll()
        case .appLogs:     appLogs.removeAll()
        case .userActions: actions.removeAll()
        }
        lock.unlock()
        // **Outside the lock, and it says *which* tab.** A response body kept on disk (ios-045)
        // belongs to an API event and has to go when that event does — but only then; clearing
        // app logs must not take the traffic's evidence with it.
        onCleared?(tab)
        onChange?()
    }

    func clearAll() {
        for tab in Tab.allCases { clear(tab) }
    }
}

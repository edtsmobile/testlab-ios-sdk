import Foundation

#if canImport(OSLog)
import OSLog
#endif

/// Reads the host app's `os_log` / `Logger` output through `OSLogStore` — an **additive
/// enhancement over a working baseline**, gated to iOS 15+ (FR-037, research R12, Delta D1).
///
/// ## Why this is not the mechanism
///
/// `OSLogStore` is the obvious way to read a host's logs on iOS and **does not exist before iOS
/// 15**. Making it the primary path would have silently violated FR-050a on every iOS 13/14
/// device — the quiet degradation FR-050b forbids. So the facade plus `stderr` interception
/// (ios-005) is the mechanism, and this only ever *adds*.
///
/// Below iOS 15 this does nothing, and says nothing. FR-050b requires an unavailable capability to
/// be presented as unavailable-on-this-OS **with a reason** — but that is for capabilities with no
/// working baseline. Here the baseline covers the requirement in full, so announcing "host log
/// reading unavailable" would report a hole that is not there.
///
/// ## What it does *not* capture, and why
///
/// Only entries with a **subsystem**, i.e. written through `Logger(subsystem:category:)` or
/// `os_log` with a named log object. `NSLog` and `print` reach the unified log with no subsystem,
/// and they are exactly what `stderr` interception already captures — taking them here too would
/// give the tester every one of those lines twice, which reads as the host logging twice.
///
/// The consequence is honest and worth stating: an `os_log(_:)` call against the default log
/// object is **not** captured here. It has no subsystem to tell it apart from an `NSLog`.
final class OSLogHostCapture {

    static let shared = OSLogHostCapture()

    /// The shortest gap between two reads of the store.
    ///
    /// **Chosen from a measurement, not a guess.** One `OSLogStore` query costs ~0.93 s on the iOS
    /// simulator and ~1.35 s on macOS — and that cost is *fixed*: it is the same for a 1-second
    /// window as for a 30-second one, with or without an `NSPredicate`, because it is the store
    /// scan rather than the entries returned. A 2-second timer would therefore have spent roughly
    /// half a core, forever, on a best-effort enhancement.
    ///
    /// So there is no timer at all: the store is read **when the tester is looking at the Logs
    /// tab**, at most this often. Nobody looking, no cost.
    static let minimumInterval: TimeInterval = 10

    /// How far back a *starting* read position is nudged, to cover the unified log's own clock.
    ///
    /// **Measured, and it is a real gap without this.** An entry written immediately after a
    /// `Date()` was captured came back with `entry.date` **10 ms earlier** than that `Date()` — the
    /// store timestamps from its own clock. Since a read filters `entry.date > since` and `readUpTo`
    /// only ever advances to entries actually seen, an entry that lands behind the opening position
    /// is skipped **permanently**, not late.
    ///
    /// 250 ms is 25× the measured skew and still short enough that "nothing from before `start`"
    /// keeps meaning what it says. Applied only when *opening* a window — never when advancing one,
    /// which would re-read and duplicate.
    static let clockSkewMargin: TimeInterval = 0.25

    /// The tag on entries that carry no category — the subsystem alone is what identifies them.
    static let untaggedCategory = "os_log"

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "testlabsdk.oslog-capture", qos: .utility)
    private var isRunning = false
    private var isReading = false
    private var lastReadStartedAt = Date.distantPast
    /// Where the last read finished, so entries are read once. A `Date` because that is what
    /// `OSLogStore` positions are built from.
    ///
    /// Only ever advanced to the newest entry actually seen, never to "now" — an entry written
    /// just before a read but not yet queryable would otherwise be stepped over and lost. Since
    /// the query costs the same whatever the window, an idle store that never advances this costs
    /// nothing extra.
    private var readUpTo = Date()

    /// Test seam: forces the below-iOS-15 branch on a runtime that has `OSLogStore`.
    ///
    /// The floor's behaviour is otherwise unprovable on this machine — no iOS 13/14 runtime is
    /// installed — and "it compiles behind `#available`" is not evidence that the fallback is
    /// silent rather than broken.
    var isSupportedOverrideForTesting: Bool?

    private init() {}

    /// Whether this OS can read the host's log store at all.
    var isSupported: Bool {
        if let override = isSupportedOverrideForTesting { return override }
        if #available(iOS 15.0, macOS 12.0, *) {
            return true
        } else {
            return false
        }
    }

    // MARK: - Lifecycle

    /// Idempotent, like every other install in the SDK. A no-op below iOS 15 — **silently**, and
    /// that silence is the requirement, not an oversight.
    ///
    /// Starting arms the reader; it does not read. The first read happens the first time the
    /// tester looks at the Logs tab, and it covers everything since this moment — so nothing
    /// written in between is lost, it simply arrives when someone is there to see it.
    func start() {
        guard isSupported else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !isRunning else { return }
        // Entries from before `start` belong to a run the SDK was not observing. Reading them
        // would backfill a session with logs from before it existed — less the skew margin, which
        // is what stops the *first* entries after `start` falling behind the window.
        readUpTo = Date().addingTimeInterval(-OSLogHostCapture.clockSkewMargin)
        lastReadStartedAt = .distantPast
        isRunning = true
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        isRunning = false
    }

    var isCapturing: Bool {
        lock.lock(); defer { lock.unlock() }
        return isRunning
    }

    /// Reads the store if it is time to — called from the inspector's Logs tab while the tester
    /// has it open (FR-029: never on their thread, and never more often than
    /// `minimumInterval`).
    ///
    /// Returns immediately; the read happens on this type's own queue.
    func refreshIfNeeded(now: Date = Date()) {
        lock.lock()
        guard isRunning, !isReading, now.timeIntervalSince(lastReadStartedAt) >= OSLogHostCapture.minimumInterval else {
            lock.unlock()
            return
        }
        lastReadStartedAt = now
        isReading = true
        lock.unlock()

        queue.async { [weak self] in
            self?.poll()
            self?.lock.lock()
            self?.isReading = false
            self?.lock.unlock()
        }
    }

    // MARK: - Reading

    /// Reads and records everything new. Runs on `queue`, never the host's main thread (FR-029).
    ///
    /// A single call here is the ~1-second query the interval above exists to ration.
    /// - Parameter from: overrides where the read starts. Tests pass a moment they captured
    ///   themselves, so a run does not depend on what an earlier one left in `readUpTo` — this
    ///   type is a singleton over a process-wide log, which is the shape that produces
    ///   order-dependent tests.
    func poll(from: Date? = nil) {
        lock.lock()
        guard isRunning || isPollingForTesting else {
            lock.unlock()
            return
        }
        // `from` is a *starting* position, so it takes the skew margin; `readUpTo` is an advancing
        // one built from entry dates the store gave us, so it must not.
        let since = from.map { $0.addingTimeInterval(-OSLogHostCapture.clockSkewMargin) } ?? readUpTo
        lock.unlock()

        let entries = OSLogHostCapture.entries(since: since)
        guard !entries.isEmpty else { return }

        lock.lock()
        // Still running? `stop` may have won the race while the store was being read — the same
        // re-check every worker in this SDK makes after taking its lock (the 2026-08-07 Decision).
        guard isRunning || isPollingForTesting else {
            lock.unlock()
            return
        }
        readUpTo = entries.map(\.date).max() ?? since
        lock.unlock()

        for entry in entries { emit(entry) }
    }

    /// Set while a test drives `poll()` directly, so the running check does not reject it.
    var isPollingForTesting = false

    /// One host log entry, reduced to what this SDK records. A plain struct so the parsing rules
    /// below are testable without a log store.
    struct Entry: Equatable {
        let date: Date
        let subsystem: String
        let category: String
        let message: String
        let level: AppLogEvent.Level
    }

    private func emit(_ entry: Entry) {
        guard let ingress = TestlabSDKCore.shared.captureIngress else { return }
        // The simulator — and a device with a debugger attached — **echoes `os_log` output to
        // `stderr`**, where ios-005 has already captured it. Measured, not assumed: one
        // `Logger.error` call produced two records, one tagged `stderr` with the console prefix
        // still on it and one tagged with its subsystem. Recording both would tell the tester the
        // host logged twice.
        //
        // The `stderr` twin arrives first and this one can be up to `minimumInterval` later, so
        // the duplicate is resolved by dropping *this* copy: nothing is ever removed from a buffer
        // after the fact. On a real device without a debugger there is no echo, and this is the
        // only copy — which is why it keeps the better tag and level there.
        guard !PlatformLogEcho.shared.hasRecentlySeen(entry.message) else { return }
        ingress.record(AppLogEvent(
            actionId: TestlabSDKCore.shared.currentActionId,
            deviceId: TestlabSDKCore.shared.deviceId,
            level: entry.level,
            tag: OSLogHostCapture.tag(subsystem: entry.subsystem, category: entry.category),
            message: entry.message,
            loggedAt: entry.date,
            // Best-effort, within the documented boundary — never `facade`, whatever the host
            // wrote it with (R12).
            source: .platform
        ))
    }

    /// `subsystem/category`, or the subsystem alone when there is no category.
    ///
    /// The tag drives the inspector's tag filter, so it has to be something a tester recognises:
    /// `com.shop.app/Checkout` names the code that logged, where a bare `os_log` would put every
    /// host log under one chip.
    static func tag(subsystem: String, category: String) -> String {
        let trimmed = category.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != untaggedCategory else { return subsystem }
        return "\(subsystem)/\(trimmed)"
    }

    /// Whether an entry is one this path should take.
    ///
    /// - **Subsystem-bearing entries only.** `NSLog` and `print` arrive with an empty subsystem and
    ///   are already captured on `stderr`; taking them here would double every one of them.
    /// - **Not the SDK's own.** An observer that observes itself produces a feedback loop, the same
    ///   rule the transport follows for `TrafficInterceptor`.
    /// - **Not Apple's frameworks (ios-111).** The process's log also carries UIKit's and the
    ///   other system frameworks' lines. iOS 18.0's UIKit writes `com.apple.UIKit/InterfaceStyle`
    ///   during ordinary use. They are not the host app's output (FR-037), and the repo owner
    ///   answered on 2026-09-23 that they don't belong in the Logs tab.
    static func shouldCapture(subsystem: String) -> Bool {
        !subsystem.trimmingCharacters(in: .whitespaces).isEmpty
            && !subsystem.hasPrefix(ownSubsystemPrefix)
            && !subsystem.hasPrefix(appleSubsystemPrefix)
    }

    static let ownSubsystemPrefix = "com.testlabsdk"
    /// With the dot, so a host named `com.applesauce` is still captured.
    static let appleSubsystemPrefix = "com.apple."
}

// MARK: - The store

extension OSLogHostCapture {

    /// Reads entries written since `date`.
    ///
    /// Returns nothing below iOS 15, which is what makes the caller's code version-free.
    static func entries(since date: Date) -> [Entry] {
        #if canImport(OSLog)
        guard #available(iOS 15.0, macOS 12.0, *) else { return [] }
        guard OSLogHostCapture.shared.isSupported else { return [] }
        // `.currentProcessIdentifier` is the scope an app is allowed to read: its own log, no
        // entitlement, no other process's data.
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return [] }
        let position = store.position(date: date)
        guard let raw = try? store.getEntries(at: position) else { return [] }

        var result: [Entry] = []
        for case let entry as OSLogEntryLog in raw {
            guard entry.date > date else { continue }
            guard shouldCapture(subsystem: entry.subsystem) else { continue }
            result.append(Entry(
                date: entry.date,
                subsystem: entry.subsystem,
                category: entry.category,
                message: entry.composedMessage,
                level: level(for: entry.level)
            ))
        }
        return result
        #else
        return []
        #endif
    }

    #if canImport(OSLog)
    /// `OSLogEntryLog.Level` → this SDK's levels.
    ///
    /// Unlike `stderr`, which carries no severity at all, the unified log records one — so this is
    /// a **mapping**, not the inference the 2026-08-03 Decision forbids. `.undefined` becomes
    /// `.info` rather than a guess, matching what the `stderr` path uses when it has nothing.
    @available(iOS 15.0, macOS 12.0, *)
    static func level(for level: OSLogEntryLog.Level) -> AppLogEvent.Level {
        switch level {
        case .debug:  return .debug
        case .info:   return .info
        case .notice: return .info
        case .error:  return .error
        case .fault:  return .error
        case .undefined: return .info
        @unknown default: return .info
        }
    }
    #endif
}

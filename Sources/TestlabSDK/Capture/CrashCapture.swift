import Darwin
import Foundation

#if canImport(UIKit)
import UIKit
#endif

/// Crash detection (FR-038, FR-038a, FR-038b, R13).
///
/// Two paths, because iOS crashes arrive two ways and they have completely different rules:
///
/// | | Runs in | Log window | Written by |
/// |---|---|---|---|
/// | Uncaught `NSException` | a normal context | full, snapshotted live | `CrashHistory`, immediately |
/// | Fatal signal | a signal handler | the pre-serialised mirror | `PendingCrash`, promoted next launch |
///
/// **In a Swift host the signal path is the common one.** `fatalError`, a force-unwrapped nil and
/// an out-of-range index are traps, not exceptions. Handling only `NSSetUncaughtExceptionHandler`
/// would miss most real crashes — which is why `plan.md` names both.
///
/// ## Chaining is not optional
///
/// Both paths **call the handler that was already installed** before doing anything else
/// irreversible, and the signal path re-raises so the process still dies the way it would have.
/// Most host apps already run Crashlytics or Sentry; an SDK that swallowed their crashes would be
/// unshippable, and FR-038b says so directly. `quickstart.md` Scenario 9 step 4 tests exactly
/// this: *"if it does not, handler chaining is broken and the SDK is unshippable into real host
/// apps."*
enum CrashCapture {

    private static let lock = NSLock()
    private static var isInstalled = false

    /// The signals that mean "this process is over". `SIGPIPE` and friends are deliberately
    /// absent — they are recoverable, and a crash report for one would be noise.
    static let handledSignals: [Int32] = [
        SIGABRT, SIGBUS, SIGFPE, SIGILL, SIGSEGV, SIGSYS, SIGTRAP
    ]

    // MARK: - Install

    /// Idempotent. Promotes any crash left behind by the previous launch first, so a crash is in
    /// history before the host has had a chance to cause another one.
    static func install(store: DeviceStore) {
        lock.lock()
        defer { lock.unlock() }
        guard !isInstalled else { return }
        isInstalled = true

        promotePendingCrash(directory: store.directory, into: store)
        // After promotion, never before it — promotion reads this file. See `removeFile`.
        store.crashWindow.removeFile()
        openPendingCrashFile(directory: store.directory)
        // After the buffer exists, and before any handler can fire.
        PendingCrash.setSessionIdForSignalHandler(store.sessions.current.sessionId)
        // A new session mid-run must reach the handler too, or a crash after the app came back to
        // the foreground would be filed under the session before it.
        store.sessions.onCurrentSessionChange = { sessionId in
            PendingCrash.setSessionIdForSignalHandler(sessionId)
        }
        installExceptionHandler()
        installSignalHandlers()
        observeBackgrounding(store: store)
    }

    /// Flush the crash window when the app backgrounds.
    ///
    /// A backgrounded app is the case most likely to be killed **without any signal we could
    /// catch** — the OS reclaims it, no handler runs, and the next launch has only whatever the
    /// mirror last wrote. Flushing here means that is the state at the moment the tester left the
    /// app, not up to a throttle interval before it.
    private static func observeBackgrounding(store: DeviceStore) {
        #if canImport(UIKit)
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { [weak store] _ in
            store?.crashWindow.flush()
        }
        #endif
    }

    private static var backgroundObserver: NSObjectProtocol?

    static func uninstall() {
        lock.lock()
        defer { lock.unlock() }
        guard isInstalled else { return }
        isInstalled = false

        if let observer = backgroundObserver {
            NotificationCenter.default.removeObserver(observer)
            backgroundObserver = nil
        }

        NSSetUncaughtExceptionHandler(qaPreviousExceptionHandler)
        qaPreviousExceptionHandler = nil

        if let numbers = qaHandledSignals, let previous = qaPreviousSignalHandlers {
            for index in 0..<Int(qaHandledSignalCount) {
                signal(numbers[index], previous[index] ?? SIG_DFL)
            }
            numbers.deallocate()
            previous.deallocate()
        }
        qaHandledSignals = nil
        qaPreviousSignalHandlers = nil
        qaHandledSignalCount = 0

        if qaCrashFileDescriptor >= 0 {
            close(qaCrashFileDescriptor)
            qaCrashFileDescriptor = -1
        }
        qaCrashFrames?.deallocate()
        qaCrashFrames = nil
        qaCrashScratch?.deallocate()
        qaCrashScratch = nil
        // Cleared before the buffer goes, so a handler that somehow fires in between writes `-`
        // rather than reading freed memory.
        qaCrashSessionIdReady = 0
        qaCrashSessionId?.deallocate()
        qaCrashSessionId = nil
        qaCrashRecorded = 0
    }

    static var isCapturing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isInstalled
    }

    /// Everything the signal handler will need, allocated while allocating is still legal.
    private static func openPendingCrashFile(directory: URL) {
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let path = directory.appendingPathComponent(PendingCrash.fileName).path

        // Truncating: a file left from a crash that was already promoted must not be re-read.
        qaCrashFileDescriptor = path.withCString { open($0, O_WRONLY | O_CREAT | O_TRUNC, 0o600) }

        qaCrashFrames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(
            capacity: PendingCrash.maximumFrames
        )
        qaCrashScratch = UnsafeMutablePointer<CChar>.allocate(capacity: 24)
        qaCrashSessionId = UnsafeMutablePointer<CChar>.allocate(
            capacity: PendingCrash.sessionIdLength
        )
    }

    private static func installExceptionHandler() {
        qaPreviousExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            // Guard first: `abort()` follows an uncaught exception, so the SIGABRT handler is
            // about to run for this same death.
            if qaCrashRecorded == 0 {
                qaCrashRecorded = 1
                CrashCapture.recordException(exception)
            }
            // Chain last, because the host's handler may not return — Crashlytics' does not.
            qaPreviousExceptionHandler?(exception)
        }
    }

    private static func installSignalHandlers() {
        // The table the handler reads lives in raw memory, allocated here. A Swift `Array`
        // would be lazily initialised behind `swift_once` and its element access is not something
        // to reason about inside a signal handler; a plain buffer is.
        let count = handledSignals.count
        let numbers = UnsafeMutablePointer<Int32>.allocate(capacity: count)
        let previous = UnsafeMutablePointer<sig_t?>.allocate(capacity: count)
        previous.initialize(repeating: nil, count: count)
        for (index, signalNumber) in handledSignals.enumerated() {
            numbers[index] = signalNumber
        }
        qaHandledSignals = numbers
        qaHandledSignalCount = Int32(count)
        qaPreviousSignalHandlers = previous

        for index in 0..<count {
            previous[index] = signal(numbers[index]) { raised in
                let hostHandler = qaHostHandler(for: raised)
                let chained = qaIsRealHandler(hostHandler)

                if qaCrashRecorded == 0 {
                    qaCrashRecorded = 1
                    qaWritePendingCrash(signalNumber: raised, handledByHost: chained)
                }

                if chained, let hostHandler = hostHandler {
                    hostHandler(raised)
                }

                // Restore and re-raise so the process dies exactly as it would have without the
                // SDK — same signal, same termination reason in the crash log the OS writes.
                // Returning from a fatal signal handler would resume the faulting instruction and
                // spin forever.
                signal(raised, SIG_DFL)
                raise(raised)
            }
        }
    }

    // MARK: - The exception path

    /// Runs in a normal context, so the full live window can be snapshotted and JSON written.
    fileprivate static func recordException(_ exception: NSException) {
        guard let store = TestlabSDKCore.shared.deviceStore else { return }
        store.crashes.record(report(for: exception, store: store))
    }

    /// Split out from `recordException` so the report can be built against an injected store —
    /// the handler itself has to reach for the shared core, because a C function pointer cannot
    /// capture one.
    static func report(for exception: NSException, store: DeviceStore) -> CrashReport {
        CrashReport(
            deviceId: TestlabSDKCore.shared.deviceId,
            // This path runs in a normal context, so the live session is simply readable
            // (ios-026). The signal path has to have written it at crash time instead.
            sessionId: store.sessions.current.sessionId,
            exceptionType: exception.name.rawValue,
            message: exception.reason ?? "",
            // `callStackSymbols` is already symbolicated, and this path can afford it.
            stackTrace: exception.callStackSymbols.joined(separator: "\n"),
            appBuild: CrashCapture.appBuild,
            osVersion: CrashCapture.osVersion,
            // A **copy** of the live buffers, so clearing the log afterwards cannot empty this
            // report (FR-035c).
            logWindow: store.snapshotForEvidence(),
            handledByHost: qaPreviousExceptionHandler != nil
        )
    }

    // MARK: - The signal path, completed on the next launch

    /// Turns the file a signal handler left behind into a `CrashReport` (FR-038a: crashes survive
    /// restart). Removes the file afterwards, so one crash is reported once.
    @discardableResult
    static func promotePendingCrash(directory: URL, into store: DeviceStore) -> CrashReport? {
        let url = directory.appendingPathComponent(PendingCrash.fileName)
        guard let record = PendingCrash.read(at: url) else {
            // A file that will not parse is removed too. Leaving it would retry the same
            // unreadable bytes on every launch for the life of the install.
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        try? FileManager.default.removeItem(at: url)

        let report = CrashReport(
            deviceId: TestlabSDKCore.shared.deviceId,
            // From the **file**, never from `store.sessions.current`: this runs on the launch after
            // the crash, and that session is a different one. Reading it here would file every
            // signal crash under the session that happened to find it.
            sessionId: record.sessionId,
            exceptionType: record.exceptionType,
            message: record.message,
            stackTrace: record.stackTrace,
            appBuild: CrashCapture.appBuild,
            osVersion: CrashCapture.osVersion,
            crashedAt: record.crashedAt,
            // Written before the crash, by `CrashWindowMirror` — the signal handler could not
            // have read the ring buffers safely.
            logWindow: store.crashWindow.loadWindow(),
            handledByHost: record.handledByHost
        )
        store.crashes.record(report)
        return report
    }

    // MARK: - Environment

    /// `CFBundleVersion`, falling back to the short version and then to a named unknown — never
    /// an empty string, which reads as "no build" rather than "not declared".
    static var appBuild: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleVersion"] as? String)
            ?? (info?["CFBundleShortVersionString"] as? String)
            ?? "unknown"
    }

    static var osVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}

/// The handlers installed before the SDK's. Globals rather than stored properties because the
/// signal handler reads them, and reading a Swift class property from a signal handler can take a
/// lock or allocate.
var qaPreviousExceptionHandler: (@convention(c) (NSException) -> Void)?

/// The signal table the handler reads, in raw memory. Allocated at install, in step with each
/// other and with `CrashCapture.handledSignals`.
var qaHandledSignals: UnsafeMutablePointer<Int32>?
var qaPreviousSignalHandlers: UnsafeMutablePointer<sig_t?>?
var qaHandledSignalCount: Int32 = 0

/// The handler installed before the SDK's, for one signal. A linear scan over seven entries —
/// a dictionary lookup would hash, and hashing allocates.
func qaHostHandler(for signalNumber: Int32) -> sig_t? {
    guard let numbers = qaHandledSignals, let previous = qaPreviousSignalHandlers else {
        return nil
    }
    for index in 0..<Int(qaHandledSignalCount) where numbers[index] == signalNumber {
        return previous[index]
    }
    return nil
}

/// Whether a slot holds a real handler rather than `SIG_DFL`/`SIG_IGN`.
///
/// Compared as raw pointers because C function pointers are not `Equatable` in Swift, and
/// `SIG_DFL` and `SIG_IGN` are sentinel addresses (0 and 1) rather than callable code — calling
/// one would jump to a null pointer, turning "chain to the host" into a second crash.
func qaIsRealHandler(_ handler: sig_t?) -> Bool {
    guard let handler = handler else { return false }
    let raw = unsafeBitCast(handler, to: UnsafeRawPointer.self)
    return raw != unsafeBitCast(SIG_DFL, to: UnsafeRawPointer.self)
        && raw != unsafeBitCast(SIG_IGN, to: UnsafeRawPointer.self)
}

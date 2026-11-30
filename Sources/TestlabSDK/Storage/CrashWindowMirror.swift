import Foundation

/// A durable, continuously-refreshed copy of the **recent** live window, kept so a crash caught
/// by a *signal* handler still has "the API + app-log activity within a window around the crash"
/// (FR-038, SC-016).
///
/// ## Why this exists at all
///
/// The uncaught-exception path can snapshot the ring buffers directly: it runs in a normal
/// context where allocating and taking a lock are legal. A **signal** handler cannot. Reading a
/// ring buffer means taking its lock, and the crash may well have happened *while that lock was
/// held* — so the snapshot would deadlock, in a signal handler, during a crash. Allocating to
/// build the window is the other half of the same trap. This is the classic way a crash reporter
/// becomes the crash, which FR-038b forbids outright.
///
/// So the work is moved off the crash path entirely: the window is serialised **ahead of time**,
/// on a background queue, and the signal handler writes only its own header. On the next launch
/// the two are joined into one `CrashReport`.
///
/// In a Swift host this is the *dominant* path, not an edge case — `fatalError`, a force-unwrapped
/// nil and an out-of-range index are traps (`SIGILL`/`SIGTRAP`), not `NSException`s. A design that
/// only carried the window for exceptions would lose it for most real crashes.
///
/// ## What it costs
///
/// The mirror lags by up to `refreshInterval`, so records from the last moment before a signal
/// crash can be missing. That is the accepted price for never touching a lock in a signal
/// handler. The exception path has no such gap.
final class CrashWindowMirror {

    static let fileName = "crash-window.json"

    /// Records of each kind held. FR-038 asks for a *window* around the crash, not the whole
    /// buffer — and this is re-serialised repeatedly, so its size is a recurring cost.
    static let maxRecordsPerKind = 50

    /// The floor between two writes. Records arrive in bursts (a screen load fires a dozen
    /// requests); rewriting per record would put the whole window on disk a dozen times for one
    /// user-visible event.
    static let refreshInterval: TimeInterval = 1.0

    private let store: EphemeralLogStore
    private let directory: URL
    private let queue = DispatchQueue(label: "com.testlabsdk.crash-window", qos: .utility)

    private let lock = NSLock()
    private var lastWrite: Date = .distantPast
    private var isRefreshScheduled = false

    init(store: EphemeralLogStore, directory: URL) {
        self.store = store
        self.directory = directory
    }

    var fileURL: URL { directory.appendingPathComponent(CrashWindowMirror.fileName) }

    /// Something was recorded or cleared. Cheap by contract — this is called from inside the
    /// live store's lock, so it must not do the work here, and must not call back into the store.
    func markDirty() {
        lock.lock()
        if isRefreshScheduled {
            lock.unlock()
            return
        }
        isRefreshScheduled = true
        let elapsed = Date().timeIntervalSince(lastWrite)
        lock.unlock()

        let delay = max(0, CrashWindowMirror.refreshInterval - elapsed)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.write()
        }
    }

    /// Writes now, ignoring the throttle. Used when the app backgrounds — the moment it is most
    /// likely to be killed without a signal we would ever see — and by tests.
    func flush() {
        queue.sync { write() }
    }

    /// The window a pending signal crash should be reported with, or an empty one if the mirror
    /// never got a chance to write.
    func loadWindow() -> LogWindow {
        guard let data = try? Data(contentsOf: fileURL) else { return CrashWindowMirror.empty }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(LogWindow.self, from: data)) ?? CrashWindowMirror.empty
    }

    /// Drops the inherited window at install, once the previous launch's crash has been promoted.
    ///
    /// The mirror file outlives the process that wrote it — that is the whole point of it. But it
    /// stays on disk after promotion too, and this launch does not overwrite it until its first
    /// record arrives. A crash in that gap would otherwise be reported carrying the **previous
    /// launch's** API and app-log activity, presented as the activity around *this* crash.
    ///
    /// Wrong evidence is worse than no evidence: an empty window reads as "nothing was captured
    /// before it died", which is true, whereas a stale one sends a tester looking for the cause of
    /// this crash through requests from a run that ended fine.
    func removeFile() {
        queue.sync { try? FileManager.default.removeItem(at: fileURL) }
    }

    static let empty = LogWindow(apiLogEvents: [], appLogEvents: [], userActions: [])

    /// Runs on `queue`, never the host's main thread (FR-029).
    private func write() {
        lock.lock()
        isRefreshScheduled = false
        lastWrite = Date()
        lock.unlock()

        let window = store.recentSnapshot(limit: CrashWindowMirror.maxRecordsPerKind)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(window) else { return }

        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        // Atomic: a half-written window read back as a crash's evidence would be worse than an
        // empty one, because it would look complete.
        try? data.write(to: fileURL, options: .atomic)
    }
}

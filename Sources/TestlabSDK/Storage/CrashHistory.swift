import Foundation

/// Browsable crash history — **device-durable**, surviving host-app restart (FR-038a, FR-035c).
///
/// This type owns storage and retrieval only. Installing the handlers that *detect* a crash
/// (`NSSetUncaughtExceptionHandler` + `signal()`, chaining to any pre-existing host handler and
/// never suppressing it, FR-038b) is ios-007.
final class CrashHistory {

    private static let fileName = "crashes.json"

    /// Crash history is browsable, not unbounded. Oldest reports drop once this many are held.
    static let maxReports = 50

    private let store: DurableStore
    private let lock = NSLock()
    private var reports: [CrashReport]

    init(store: DurableStore) {
        self.store = store
        self.reports = store.load(CrashReport.self, from: CrashHistory.fileName)
    }

    /// All retained crashes, most recent first — the order crash history is browsed in.
    var all: [CrashReport] {
        lock.lock(); defer { lock.unlock() }
        return reports.sorted { $0.crashedAt > $1.crashedAt }
    }

    /// Records a crash. Its `logWindow` must already be a **copy** taken at crash time, so
    /// clearing the live buffers afterwards cannot empty it (FR-038).
    func record(_ report: CrashReport) {
        lock.lock(); defer { lock.unlock() }
        reports.append(report)
        if reports.count > CrashHistory.maxReports {
            reports = reports
                .sorted { $0.crashedAt > $1.crashedAt }
                .prefix(CrashHistory.maxReports)
                .map { $0 }
        }
        store.save(reports, to: CrashHistory.fileName)
    }

    func report(withId id: UUID) -> CrashReport? {
        lock.lock(); defer { lock.unlock() }
        return reports.first { $0.crashId == id }
    }

    /// Removes one crash, from memory and from the file. `false` when no crash has that id.
    ///
    /// The tester's delete, always behind a confirmation (ios-115, following Android's `3593bcb`).
    /// Durable (FR-035c) means a crash survives a restart, not that nobody may remove it; a session
    /// archive is durable too and has been deletable since ios-058.
    @discardableResult
    func delete(_ crashId: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let index = reports.firstIndex(where: { $0.crashId == crashId }) else { return false }
        reports.remove(at: index)
        store.save(reports, to: CrashHistory.fileName)
        return true
    }

    /// Empties the history **and its file**. The tester's "Clear all", always behind a
    /// confirmation (ios-119, Android's `CLEAR ALL`). Returns how many were removed.
    @discardableResult
    func removeAll() -> Int {
        lock.lock(); defer { lock.unlock() }
        let count = reports.count
        reports = []
        store.save(reports, to: CrashHistory.fileName)
        return count
    }

    /// Test seam, kept as its own name so a test's cleanup reads as cleanup.
    ///
    /// Tests need it because this store outlives the test process: a UI test asserting "no crashes
    /// yet" would otherwise be reading whatever earlier tests left in Application Support, the
    /// same trap session archives sprang at ios-016.
    func removeAllForTesting() { removeAll() }
}

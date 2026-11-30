import Foundation

/// Bug reports filed on this device — **durable**, surviving host-app restart (FR-035c).
///
/// Storage and retrieval only, mirroring `CrashHistory`: minting a report from the live buffers is
/// `TestlabSDK.submitBugReport` (ios-075), and streaming it is the `bug_report` frame (ios-074).
///
/// Android keeps these in Room with no cap. This caps at 50 for the reason `CrashHistory` does:
/// the device is not the system of record — the desktop is — and an unbounded durable file on a
/// tester's phone grows for the life of the install with nothing to prune it.
final class BugReportStore {

    private static let fileName = "bug-reports.json"

    /// Filed reports are browsable, not unbounded. Oldest drop once this many are held.
    static let maxReports = 50

    private let store: DurableStore
    private let lock = NSLock()
    private var reports: [BugReport]

    init(store: DurableStore) {
        self.store = store
        self.reports = store.load(BugReport.self, from: BugReportStore.fileName)
    }

    /// All retained reports, newest first — the order a list is read in.
    var all: [BugReport] {
        lock.lock(); defer { lock.unlock() }
        return reports.sorted { $0.createdAt > $1.createdAt }
    }

    /// Files a report. Its `context` must already be a **copy** taken when the tester submitted,
    /// so clearing the live buffers afterwards cannot empty it — the rule `CrashHistory.record`
    /// states for the same reason.
    func record(_ report: BugReport) {
        lock.lock(); defer { lock.unlock() }
        reports.append(report)
        if reports.count > BugReportStore.maxReports {
            reports = reports
                .sorted { $0.createdAt > $1.createdAt }
                .prefix(BugReportStore.maxReports)
                .map { $0 }
        }
        persistLocked()
    }

    func report(withId id: UUID) -> BugReport? {
        lock.lock(); defer { lock.unlock() }
        return reports.first { $0.bugId == id }
    }

    /// Stamps a report as accepted by the desktop.
    ///
    /// Returns `false` for an id this device never filed rather than creating one: an ack for a
    /// bug that does not exist here is a desktop bug, and inventing a local record to match it
    /// would hide it.
    @discardableResult
    func markSynced(bugId: UUID, at date: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let index = reports.firstIndex(where: { $0.bugId == bugId }) else { return false }
        reports[index].syncedAt = date
        persistLocked()
        return true
    }

    /// Reports still to be streamed — what a reconnect re-sends (the shape ios-037 established for
    /// crashes).
    var unsynced: [BugReport] {
        lock.lock(); defer { lock.unlock() }
        return reports.filter { $0.syncedAt == nil }.sorted { $0.createdAt < $1.createdAt }
    }

    /// Test seam: empties the store **and its file**. No product path — a filed bug is evidence,
    /// and `sdk-public-api.md` offers no delete. Tests need it because this store outlives the
    /// test process, the trap ios-016 and `CrashHistory` both document.
    func removeAllForTesting() {
        lock.lock(); defer { lock.unlock() }
        reports = []
        persistLocked()
    }

    private func persistLocked() {
        store.save(reports, to: BugReportStore.fileName)
    }
}

import Foundation

/// Why a capture could not be admitted to the library.
public enum CaptureLibraryError: Error, Equatable {

    /// The cap cannot be honoured without evicting bug-attached evidence, so the new capture is
    /// refused instead (FR-047, FR-047a). Refusing is the *correct* outcome: the alternatives
    /// are destroying protected evidence or failing silently, and both are worse than telling
    /// the tester the library is full and what to delete.
    case libraryFullOfProtectedEvidence(neededBytes: Int, reclaimableBytes: Int)

    /// A single capture larger than the entire cap. No amount of eviction can fit it.
    case captureExceedsEntireLimit(byteSize: Int, limitBytes: Int)
}

/// The on-device capture library — **device-durable**, capped, and eviction-safe.
///
/// Cap defaults to 500 MB and is host-configurable (FR-047). Eviction takes the **oldest
/// unattached** capture first and **never** one attached to a Bug.
final class CaptureLibrary {

    private static let fileName = "captures.json"

    private let store: DurableStore
    private let lock = NSLock()
    private var captures: [ScreenCapture]

    /// The bytes behind the metadata. Owned here rather than by callers so that **a capture
    /// leaving the library always takes its file with it** — see `CaptureFileStore`.
    let files: CaptureFileStore

    /// Host-configurable total cap in bytes (FR-047).
    let limitBytes: Int

    init(
        store: DurableStore,
        files: CaptureFileStore,
        limitBytes: Int = TestlabSDKConfig.defaultCaptureLibraryLimitBytes
    ) {
        self.store = store
        self.files = files
        self.limitBytes = limitBytes
        // Reload from disk — this is what makes the library survive a restart (FR-035c).
        self.captures = store.load(ScreenCapture.self, from: CaptureLibrary.fileName)

        // Anything on disk that no record claims cannot be reached by eviction, which only knows
        // about records. A crash between writing bytes and persisting metadata leaves exactly
        // that, and it would otherwise sit in the host's container forever.
        files.removeOrphans(keeping: Set(captures.map(\.captureId)))
    }

    /// All captures, oldest first.
    var all: [ScreenCapture] {
        lock.lock(); defer { lock.unlock() }
        return captures.sorted { $0.capturedAt < $1.capturedAt }
    }

    var totalBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return captures.reduce(0) { $0 + $1.byteSize }
    }

    /// Admits a capture, evicting oldest **unattached** captures if needed to stay under the cap.
    ///
    /// - Throws: `CaptureLibraryError` when the cap cannot be met without touching protected
    ///   evidence. The library is left unchanged in that case — a partial eviction that then
    ///   refuses would destroy captures for nothing.
    /// - Returns: the captures evicted to make room, oldest first.
    @discardableResult
    func add(_ capture: ScreenCapture) throws -> [ScreenCapture] {
        lock.lock(); defer { lock.unlock() }

        guard capture.byteSize <= limitBytes else {
            throw CaptureLibraryError.captureExceedsEntireLimit(
                byteSize: capture.byteSize, limitBytes: limitBytes
            )
        }

        var retained = captures
        var evicted: [ScreenCapture] = []
        var used = retained.reduce(0) { $0 + $1.byteSize }

        while used + capture.byteSize > limitBytes {
            // Oldest unattached first. A bug-attached capture is never a candidate (FR-047).
            let candidates = retained
                .filter { !$0.isAttachedToBug }
                .sorted { $0.capturedAt < $1.capturedAt }

            guard let oldest = candidates.first else {
                let reclaimable = retained
                    .filter { !$0.isAttachedToBug }
                    .reduce(0) { $0 + $1.byteSize }
                throw CaptureLibraryError.libraryFullOfProtectedEvidence(
                    neededBytes: used + capture.byteSize - limitBytes,
                    reclaimableBytes: reclaimable
                )
            }

            retained.removeAll { $0.captureId == oldest.captureId }
            evicted.append(oldest)
            used -= oldest.byteSize
        }

        retained.append(capture)
        captures = retained
        persistLocked()
        // Metadata gone ⇒ bytes gone. Done after the metadata is persisted, so a crash in between
        // leaves an orphaned *file* (swept at next start) rather than a record pointing at
        // nothing — a capture that shows in the library and cannot be opened is worse than a
        // stray file nobody sees.
        files.delete(captureIds: evicted.map(\.captureId))
        return evicted
    }

    /// Called when a capture becomes bug-attached, so its binary can be queued for the desktop.
    ///
    /// A closure rather than a direct call so `Storage/` does not reach up into `Transport/` — the
    /// same inversion `CaptureStreamSink` and `SDKOwnedWindow` made for their layers.
    var onAttached: ((UUID) -> Void)?

    /// Attaches a capture to a Bug, which also makes it permanently safe from auto-eviction, and
    /// queues its binary for transfer to the paired desktop (FR-044).
    @discardableResult
    func attach(captureId: UUID, toBug bugId: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let index = captures.firstIndex(where: { $0.captureId == captureId }) else {
            return false
        }
        let old = captures[index]
        captures[index] = ScreenCapture(
            captureId: old.captureId,
            type: old.type,
            sessionId: old.sessionId,
            desktopTestCaseId: old.desktopTestCaseId,
            bugId: bugId,
            deviceId: old.deviceId,
            screenContext: old.screenContext,
            appBuild: old.appBuild,
            capturedAt: old.capturedAt,
            durationMs: old.durationMs,
            byteSize: old.byteSize,
            localPath: old.localPath,
            // Attaching queues it for transfer via the desktop; it is not stored yet (FR-044a).
            uploadState: .pending,
            remoteRef: old.remoteRef,
            isPartial: old.isPartial,
            source: old.source
        )
        persistLocked()
        lock.unlock()
        // Outside the lock, and **after** the metadata is persisted: the record has to survive a
        // crash mid-transfer, or the capture would be sending bytes for a bug link that is gone on
        // the next launch. Metadata syncs independently of the binary (FR-044b) — this is that
        // ordering made real.
        onAttached?(captureId)
        lock.lock()
        return true
    }

    /// The desktop holds the whole object, checksum verified (ios-168): its `media_chunk_ack`
    /// reached the capture's size. The one way a capture becomes `stored`.
    @discardableResult
    func markStored(captureId: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let index = captures.firstIndex(where: { $0.captureId == captureId }),
              captures[index].uploadState != .stored
        else { return false }
        let old = captures[index]
        captures[index] = ScreenCapture(
            captureId: old.captureId,
            type: old.type,
            sessionId: old.sessionId,
            desktopTestCaseId: old.desktopTestCaseId,
            bugId: old.bugId,
            deviceId: old.deviceId,
            screenContext: old.screenContext,
            appBuild: old.appBuild,
            capturedAt: old.capturedAt,
            durationMs: old.durationMs,
            byteSize: old.byteSize,
            localPath: old.localPath,
            uploadState: .stored,
            remoteRef: old.remoteRef,
            isPartial: old.isPartial,
            source: old.source
        )
        persistLocked()
        return true
    }

    /// Explicit user deletion. Unlike eviction, this may remove a bug-attached capture — the
    /// tester is allowed to delete their own evidence deliberately (FR-043); the SDK is only
    /// forbidden from doing it *automatically*.
    @discardableResult
    func delete(captureId: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let before = captures.count
        captures.removeAll { $0.captureId == captureId }
        guard captures.count != before else { return false }
        persistLocked()
        files.delete(captureId: captureId)
        return true
    }

    /// Batch deletion, for the library's management mode (ios-084).
    ///
    /// **One lock and one persist**, not N of each: deleting twelve captures by calling
    /// `delete(captureId:)` twelve times rewrites the index file twelve times, and a crash halfway
    /// through leaves an index that disagrees with what is on disk at whichever point it stopped.
    /// Returns how many were actually removed — an id the tester selected and something else
    /// evicted in between is not an error, it is just gone.
    @discardableResult
    func delete(captureIds: [UUID]) -> Int {
        lock.lock(); defer { lock.unlock() }
        let ids = Set(captureIds)
        guard !ids.isEmpty else { return 0 }
        let before = captures.count
        captures.removeAll { ids.contains($0.captureId) }
        let removed = before - captures.count
        guard removed > 0 else { return 0 }
        persistLocked()
        // After the index is durable: a file deleted with the index still naming it is a broken
        // row, while an index written first leaves at worst an orphaned file the next eviction
        // reclaims. Same ordering `delete(captureId:)` uses.
        for id in ids { files.delete(captureId: id) }
        return removed
    }

    /// Caller must hold `lock`.
    private func persistLocked() {
        store.save(captures, to: CaptureLibrary.fileName)
    }
}

import Foundation

/// One capture session: the run of the host app the tester is looking at, or a past one they can
/// reopen read-only (FR-027d).
///
/// Deliberately **not** in `Model/`: that directory holds the five entities `data-model.md` fixes
/// verbatim for cross-SDK parity, and this is none of them. A session is device-local bookkeeping —
/// the desktop already has its own notion of a session, and nothing here goes on the wire.
struct RecordedSession: Codable, Equatable, Identifiable {

    var id: UUID { sessionId }

    let sessionId: UUID
    /// Renameable by the tester (FR-027d). Defaults to the start time, which is what the design's
    /// session chip shows.
    var name: String
    let startedAt: Date
    /// When the session was last archived — the newest moment its stored records describe. `nil`
    /// while it is the live session.
    var archivedAt: Date?
    /// How many records the archive holds, for the list's "N entries" subtitle. Stored rather than
    /// counted on demand so the list does not have to read every archive file to draw itself.
    var recordCount: Int

    init(
        sessionId: UUID = UUID(),
        name: String,
        startedAt: Date = Date(),
        archivedAt: Date? = nil,
        recordCount: Int = 0
    ) {
        self.sessionId = sessionId
        self.name = name
        self.startedAt = startedAt
        self.archivedAt = archivedAt
        self.recordCount = recordCount
    }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case name
        case startedAt = "started_at"
        case archivedAt = "archived_at"
        case recordCount = "record_count"
    }

    /// The word every default session name starts with. **Named so a screen that wants to label
    /// one can ask whether it already says it** rather than assuming (ios-102): prefixing
    /// unconditionally produced "Session: Session 2026-09-21 14:05:11" on the bug report.
    static let namePrefix = "Session"

    /// The default name: the time the session began, which is what the tester recognises it by
    /// before they rename it.
    static func defaultName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "\(namePrefix) \(formatter.string(from: date))"
    }
}

/// Session history: the live session, the archived ones, and the records each archive holds
/// (FR-027d).
///
/// ## Why an archive exists at all
///
/// The live buffers are bounded and in-memory (`EphemeralLogStore`), so a past session's records
/// are gone the moment the process ends. Reopening one therefore needs them written down first.
/// This is **not** a merge of the durability classes the constitution keeps apart: the live
/// buffers stay exactly as they were, and an archive is a *copy* taken from them — the same
/// relationship `CrashWindowMirror` already has.
///
/// ## What the archive is not
///
/// It is not a log of everything that ever happened. An archive holds what the ring buffers held
/// at snapshot time, so a long session's early records are already gone before it is written. The
/// history is capped at `maxSessions` — and when it is full, archiving **stops** rather than
/// deleting the oldest to make room (ios-058).
final class SessionStore {

    private static let indexFile = "sessions.json"

    /// How many archives this history keeps — **host-configurable** since ios-059
    /// (`TestlabSDKConfig.maxSessions`, default 20).
    ///
    /// Enough to cover a testing afternoon without letting archives grow without bound. Each is at
    /// most three full ring buffers, so the cap is on files, not bytes.
    ///
    /// Raised from 10 at ios-058, together with saying out loud that it exists: an archive that
    /// vanishes is not the same as a ring buffer wrapping. The buffers are live working data
    /// (FR-035a) and a tester expects them to roll; a session archive is **durable**, the tester
    /// deliberately kept it, and deleting one silently loses work they believed was saved. That
    /// reasoning is why the knob moves the *number* and not the policy: at the cap archiving still
    /// refuses rather than evicting, whatever the host set.
    ///
    /// An instance value, not a static: a static one would let a call site keep reading 20 while
    /// the store it is describing was configured to 5, and nothing would fail.
    let maxSessions: Int

    private let store: DurableStore
    private let directory: URL
    private let lock = NSLock()
    private var sessions: [RecordedSession]

    /// The session being captured into right now. Never archived under its own hand — the live
    /// buffers *are* its records until it is.
    private(set) var current: RecordedSession

    /// The live session's id, read under the lock: capture paths stamp it on every record from
    /// whatever thread they run on (ios-161).
    var currentSessionId: UUID {
        lock.lock(); defer { lock.unlock() }
        return current.sessionId
    }

    init(
        store: DurableStore,
        directory: URL,
        maxSessions: Int = TestlabSDKConfig.defaultMaxSessions,
        now: Date = Date()
    ) {
        self.store = store
        self.maxSessions = maxSessions
        self.directory = directory
        self.sessions = store.load(RecordedSession.self, from: SessionStore.indexFile)
        self.current = RecordedSession(name: RecordedSession.defaultName(for: now), startedAt: now)

        // Sweep archives whose index entry is gone — the mirror of `CaptureLibrary`'s orphan sweep,
        // and for the same reason: metadata and bytes live apart, so one of them can be left behind
        // by a crash between the two writes.
        sweepOrphanedArchives()
    }

    /// Every session, newest first: the live one, then the archives, **each once**.
    ///
    /// Backgrounding archives the live session's snapshot into `sessions` while it stays `current`,
    /// so until the next launch the index holds it too. Listed as both, the live session appeared
    /// twice in the history, both rows "live" (ios-142, seen on the owner's phone). The live row is
    /// the one kept: it is the same session, and `archiveCurrent` keeps `current` up to date.
    var all: [RecordedSession] {
        lock.lock(); defer { lock.unlock() }
        let live = current.sessionId
        return [current] + sessions.filter { $0.sessionId != live }.sorted { $0.startedAt > $1.startedAt }
    }

    /// The archived sessions only — what "past sessions" means in the history list.
    var archived: [RecordedSession] {
        lock.lock(); defer { lock.unlock() }
        return sessions.sorted { $0.startedAt > $1.startedAt }
    }

    func isCurrent(_ sessionId: UUID) -> Bool { sessionId == current.sessionId }

    // MARK: - Archiving

    /// Writes the live window as the current session's archive.
    ///
    /// Called when the host app leaves the foreground — the last moment the SDK is reliably given
    /// before a kill. A session killed *while in the foreground* keeps whatever the previous
    /// snapshot held; there is no hook that fires reliably at that point, and pretending otherwise
    /// by writing on every record would put file I/O on every capture path (FR-029).
    ///
    /// Re-archiving the same session overwrites its file rather than appending: the window is
    /// already the whole of what the buffers hold.
    ///
    /// **Refuses once the history is full** (ios-058), returning `nil` rather than making room.
    /// The old behaviour deleted the oldest archive to hold the count at the cap — silently, at a
    /// moment nobody is looking, and permanently: an archive is durable data the tester chose to
    /// keep, not a ring buffer they expect to roll. Refusing keeps the cap real *and* keeps
    /// deletion a decision somebody made. The caller is expected to say so out loud.
    @discardableResult
    func archiveCurrent(_ window: LogWindow, at date: Date = Date()) -> RecordedSession? {
        lock.lock()
        var session = current

        // Re-archiving a session already in the list is an update, not a new one, so it is allowed
        // at capacity — refusing it would mean a full history froze the live session's own record.
        let isUpdate = sessions.contains { $0.sessionId == session.sessionId }
        if !isUpdate, sessions.count >= maxSessions {
            lock.unlock()
            return nil
        }
        session.archivedAt = date
        session.recordCount =
            window.apiLogEvents.count + window.appLogEvents.count + window.userActions.count
        current = session

        // The window is written **before** the index entry. A crash in between leaves a file with
        // no entry, which the orphan sweep collects; the other order would leave an entry pointing
        // at nothing — a session in the list that opens onto an empty archive.
        write(window, for: session.sessionId)
        sessions.removeAll { $0.sessionId == session.sessionId }
        sessions.append(session)
        persistLocked()
        lock.unlock()
        return session
    }

    /// Ends the live session and starts a fresh one — a new launch, in other words.
    /// Set by `CrashCapture`, which pre-renders the id for its signal handler (ios-026). A
    /// closure rather than a direct call because `Storage/` must not reach up into `Capture/` —
    /// the same direction the layer chain requires everywhere else.
    var onCurrentSessionChange: ((UUID) -> Void)?

    func startNewSession(now: Date = Date()) {
        lock.lock()
        current = RecordedSession(name: RecordedSession.defaultName(for: now), startedAt: now)
        let started = current.sessionId
        lock.unlock()
        // Outside the lock: the handler re-renders a buffer and must not be able to re-enter here.
        onCurrentSessionChange?(started)
    }

    /// The records an archived session holds, or `nil` if it has none — a session that never
    /// reached the background is in the index only once it is archived, so this is the honest
    /// answer for one whose file was swept or never written.
    func window(for sessionId: UUID) -> LogWindow? {
        let url = archiveURL(for: sessionId)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LogWindow.self, from: data)
    }

    // MARK: - Editing (FR-027d)

    /// - Returns: `false` when the name is blank or the session is unknown, so the caller can say
    ///   so rather than silently keeping the old name.
    @discardableResult
    func rename(_ sessionId: UUID, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        lock.lock(); defer { lock.unlock() }

        // A session can be **both** live and archived: backgrounding writes an archive, and the
        // session carries on if the tester returns to the app. So both places are updated, not one
        // or the other — renaming the live session after it had been backgrounded once used to
        // change only the in-memory copy and revert on the next launch.
        let isCurrent = sessionId == current.sessionId
        if isCurrent { current.name = trimmed }

        if let index = sessions.firstIndex(where: { $0.sessionId == sessionId }) {
            sessions[index].name = trimmed
            persistLocked()
            return true
        }
        // Live and never archived: the name rides along when it is.
        return isCurrent
    }

    /// Deletes an archived session **and its records**. The live session cannot be deleted — it is
    /// what is being captured into.
    @discardableResult
    func delete(_ sessionId: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard sessionId != current.sessionId,
              let index = sessions.firstIndex(where: { $0.sessionId == sessionId })
        else { return false }

        sessions.remove(at: index)
        persistLocked()
        // Metadata gone ⇒ bytes gone (the 2026-08-10 Decision). Deleted after the index is written,
        // so an interruption leaves an orphan file the sweep collects rather than an entry pointing
        // at nothing.
        try? FileManager.default.removeItem(at: archiveURL(for: sessionId))
        return true
    }

    // MARK: - Files

    private func archiveURL(for sessionId: UUID) -> URL {
        directory.appendingPathComponent("session-\(sessionId.uuidString).json")
    }

    private func write(_ window: LogWindow, for sessionId: UUID) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(window) else { return }
        // Atomic for the same reason the durable store is: a half-written archive reads as valid.
        try? data.write(to: archiveURL(for: sessionId), options: .atomic)
    }

    /// Whether the history is full — no further session can be archived until one is deleted
    /// (ios-058).
    ///
    /// **Derived, not remembered.** A stored flag would need its own FR-055 justification and
    /// could disagree with the list it describes; the list is the truth.
    var isAtCapacity: Bool {
        lock.lock(); defer { lock.unlock() }
        return sessions.count >= maxSessions
    }

    /// Caller must hold `lock`.
    private func persistLocked() {
        store.save(sessions, to: SessionStore.indexFile)
    }

    private func sweepOrphanedArchives() {
        let known = Set(sessions.map { archiveURL(for: $0.sessionId).lastPathComponent })
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        )) ?? []
        for url in contents where url.lastPathComponent.hasPrefix("session-")
            && !known.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

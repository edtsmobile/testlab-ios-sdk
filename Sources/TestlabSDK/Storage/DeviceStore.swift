import Foundation

/// The device store — the SDK's only persistence surface.
///
/// It holds the two durability classes side by side but **structurally apart** (`data-model.md`:
/// "getting an entity into the wrong durability class is the most consequential mistake
/// available in this data model"):
///
/// | Class | Holds | Lifetime |
/// |---|---|---|
/// | `live` | API log events, app log events, user actions | bounded ring buffers, clearable (FR-035a) |
/// | `captures` / `crashes` / `bugs` | screen captures, crash reports, filed bugs | durable across restart (FR-035c) |
///
/// The two never share storage, which is what makes "clear the log" incapable of reaching
/// evidence. Evidence takes **copies** of live data via `snapshotForEvidence()`, never
/// references into the buffers.
final class DeviceStore {

    /// Ephemeral, ring-buffered, clearable live working data.
    let live: EphemeralLogStore

    /// Device-durable capture library, capped and eviction-safe.
    let captures: CaptureLibrary

    /// Response bodies with no text preview, kept on disk so the tester sees the picture rather
    /// than `<8090 bytes, not UTF-8>` (ios-045). **Live, not durable** — see the type.
    let binaryBodies: BinaryBodyStore

    /// Device-durable crash history.
    let crashes: CrashHistory

    /// Bug reports filed on this device (ios-073). Durable beside `crashes` and for the same
    /// reason: a tester who files a bug and force-quits the host must not lose it.
    let bugs: BugReportStore

    /// Session history and the archives a past session is replayed from (FR-027d).
    let sessions: SessionStore

    /// Where the durable half lives. Published so `CrashCapture` can pre-open its pending-crash
    /// file in the same place, rather than resolving the directory a second time and drifting.
    let directory: URL

    /// A rolling copy of the recent live window, for the signal crash path (ios-007).
    ///
    /// Note this is **not** a third durability class: it is staging for evidence, holds only what
    /// the ring buffers already hold, and is cleared whenever they are. It exists because a
    /// signal handler cannot read a ring buffer safely — see `CrashWindowMirror`.
    let crashWindow: CrashWindowMirror

    init(
        directory: URL = DurableStore.defaultDirectory(),
        captureLibraryLimitBytes: Int = TestlabSDKConfig.defaultCaptureLibraryLimitBytes,
        maxSessions: Int = TestlabSDKConfig.defaultMaxSessions,
        bufferCapacity: Int = EphemeralLogStore.defaultCapacity
    ) {
        self.directory = directory
        let durable = DurableStore(directory: directory)
        let liveStore = EphemeralLogStore(capacity: bufferCapacity)
        self.live = liveStore
        self.captures = CaptureLibrary(
            store: durable,
            files: CaptureFileStore(
                directory: CaptureFileStore.defaultDirectory(base: directory)
            ),
            limitBytes: captureLibraryLimitBytes
        )
        self.binaryBodies = BinaryBodyStore(
            directory: BinaryBodyStore.defaultDirectory(base: directory)
        )
        self.crashes = CrashHistory(store: durable)
        self.bugs = BugReportStore(store: durable)
        self.sessions = SessionStore(store: durable, directory: directory, maxSessions: maxSessions)
        let mirror = CrashWindowMirror(store: liveStore, directory: directory)
        self.crashWindow = mirror

        // Records *and* clears both reach the mirror — a mirror that only heard about records
        // would keep serving data the tester had cleared (FR-035a).
        // Weak: the store owns the mirror, and the mirror owns the live store the closure lives
        // on, so a strong capture here would be a retain cycle through three objects.
        liveStore.onChange = { [weak mirror] in mirror?.markDirty() }
        // A body belongs to its API event (FR-035a), so clearing that tab takes the bytes too.
        // Weak for the same reason the mirror is: the store owns this.
        let bodies = binaryBodies
        liveStore.onCleared = { [weak bodies] tab in
            guard tab == .apiTraffic else { return }
            bodies?.clearAll()
        }
    }

    /// A point-in-time copy of the live buffers, for embedding in a crash report or a bug's
    /// evidence window. A **copy**, deliberately — see `CrashReport.logWindow`.
    func snapshotForEvidence() -> LogWindow {
        live.snapshot()
    }
}

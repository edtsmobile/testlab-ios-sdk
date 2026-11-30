import Foundation

/// The embeddable QA capture SDK.
///
/// This is the UIKit entry point and the shared public surface. SwiftUI hosts get the
/// `.testlabSDK(config:)` modifier in `TestlabSDK+SwiftUI.swift`; both reach the same `TestlabSDKCore`, so
/// capture behaviour, overlay presentation and captured data are identical in either host
/// style (FR-049, FR-049a). A mixed host may use either — one call is enough.
///
/// Integration is a dependency plus one call. No source vendoring, no build-system change
/// (FR-000b, TC-005).
///
/// ```swift
/// // UIKit — application(_:didFinishLaunchingWithOptions:)
/// TestlabSDK.start(config: TestlabSDKConfig())
/// ```
public enum TestlabSDK {

    /// Starts capture with the given configuration.
    ///
    /// Safe to call more than once: the first call wins and later calls are no-ops, so a mixed
    /// SwiftUI + UIKit host cannot half-configure the SDK by reaching `start` from both sides.
    ///
    /// - Parameter config: the host-facing configuration. Defaults to overlay mode.
    public static func start(config: TestlabSDKConfig = TestlabSDKConfig()) {
        TestlabSDKCore.shared.start(config: config)
    }

    /// A stable, copyable device identifier for manual allowlist registration on the desktop
    /// (FR-028). This is a routing control, not proof of identity (FR-020).
    public static var deviceId: String {
        TestlabSDKCore.shared.deviceId
    }

    /// Whether `start` has been called and accepted.
    public static var isRunning: Bool {
        TestlabSDKCore.shared.isRunning
    }

    /// The mode the SDK is running in, or `nil` before `start`.
    public static var mode: TestlabSDKMode? {
        TestlabSDKCore.shared.activeConfig?.mode
    }

    /// Stops capturing the host's activity (FR-027).
    ///
    /// API traffic, app logs and user actions stop being recorded and streamed. What deliberately
    /// keeps working: the connection (the desktop is what resumes capture), crash capture, and an
    /// explicitly requested screenshot — see `CaptureGate` for why each.
    ///
    /// The overlay says so while this is in effect (FR-050b). Idempotent, and safe from any thread.
    public static func pauseCapture() {
        TestlabSDKCore.shared.captureGate.setPaused(true)
    }

    /// Resumes capture after `pauseCapture()` (FR-027).
    ///
    /// Records made while paused were never captured — resuming starts recording again, it does
    /// not backfill. Nothing in the SDK could: the point of a pause is that nothing was kept.
    public static func resumeCapture() {
        TestlabSDKCore.shared.captureGate.setPaused(false)
    }

    /// Whether capture is currently paused.
    ///
    /// Not in `sdk-public-api.md`'s capability table, and deliberately additive rather than a
    /// contract change: a host that can pause has to be able to render its own state, and a
    /// write-only toggle is the shape FR-050b warns about. Android needs the same reader before
    /// this is claimed as parity — noted for ios-018.
    public static var isCapturePaused: Bool {
        TestlabSDKCore.shared.captureGate.isPaused
    }

    /// Clears one live buffer (FR-035a).
    ///
    /// Live working data only. This is structurally incapable of reaching crash reports or the
    /// capture library, which are durable and take *copies* of these records (FR-035c) — clearing
    /// the log can never destroy evidence already captured.
    ///
    /// The overlay's own clear asks for confirmation first (FR-027b); this is the programmatic
    /// door `sdk-public-api.md` publishes, and it does what it is told.
    public static func clearLog(tab: QACaptureTab) {
        TestlabSDKCore.shared.deviceStore?.live.clear(tab)
    }

    /// Takes a screenshot of the host app and files it in the on-device capture library
    /// (FR-040, FR-043).
    ///
    /// The SDK's own overlay is excluded (FR-046) — it lives in its own window and is simply not
    /// among the host windows drawn. Works with or without a session running (FR-040), and the
    /// capture stays device-local until the tester explicitly attaches or shares it (FR-048).
    ///
    /// Safe to call from any thread; rendering hops to the main thread and everything after it
    /// leaves again (FR-029).
    ///
    /// ```swift
    /// TestlabSDK.captureScreenshot()
    /// ```
    ///
    /// - Parameter completion: optional, called on the main queue. Failures are values, not
    ///   traps: a blocked capture must never disrupt the host app (FR-047).
    public static func captureScreenshot(
        completion: ((Result<ScreenCapture, ScreenshotError>) -> Void)? = nil
    ) {
        #if canImport(UIKit)
        // The same derivation user actions use (ios-006), so a capture and the actions around it
        // name the same screen — a capture labelled differently from the tap that preceded it
        // would be read as a different screen.
        ScreenshotRecorder.capture(
            screenContext: UserActionCapture.currentScreenContext(), completion: completion
        )
        #else
        completion?(.failure(.noHostContent))
        #endif
    }

    /// Pairs with a desktop from a scanned QR payload (FR-016, FR-020).
    ///
    /// The payload is the JSON the desktop's QR encodes: `ws_url`, a single-use `token` with a
    /// 5-minute TTL, and the `contract_version` it speaks (R4). The SDK **presents** the token
    /// and never mints one, and holds no user credential of any kind (FR-055).
    ///
    /// Normally the tester scans from the overlay and never calls this; it exists because
    /// `sdk-public-api.md` publishes it, and because a host with its own provisioning flow may
    /// have the payload already.
    ///
    /// - Returns: the failure, if the payload could not be used. `nil` on success.
    @discardableResult
    public static func pair(payload: String) -> PairingError? {
        switch PairingPayload.parse(payload) {
        case .failure(let error):
            return error
        case .success(let parsed):
            PairingCoordinator.shared.pair(with: parsed)
            return nil
        }
    }

    /// Drops the connection and forgets the desktop, so the next pairing needs a fresh scan.
    public static func unpair() {
        PairingCoordinator.shared.unpair()
    }

    /// Whether the SDK is connected to a desktop right now.
    public static var isPaired: Bool {
        PairingCoordinator.shared.isPaired
    }

    // MARK: - Screen recording (FR-041, FR-045, FR-045a)

    /// Why a recording could not start, in words a tester can act on (FR-050b).
    public struct RecordingError: Error, Equatable {
        public let message: String
    }

    /// Whether a manual recording is running (Android's `isManualRecordingActive`, 1.8.0).
    public static var isRecording: Bool {
        #if canImport(UIKit) && canImport(AVFoundation)
        return ManualRecording.shared.isRecording
        #else
        return false
        #endif
    }

    /// Starts a manual recording of the host app, Android's `startManualRecording` (1.8.0).
    ///
    /// The same recording the overlay's Record starts (ios-082, ios-139): the dashcam's capture,
    /// so it needs `config.enableScreenRecording` and the tester's permission; it stops itself at
    /// `config.recordingMaxDuration` (FR-045a); leaving the app keeps it as a partial recording
    /// (FR-045). In `overlay` mode the FAB shows it. The SDK's own overlay is never in it.
    ///
    /// - Returns: why it could not start, as a value. Nothing here traps in a host app.
    @discardableResult
    public static func startRecording() -> Result<Void, RecordingError> {
        #if canImport(UIKit) && canImport(AVFoundation)
        return startRecording(source: nil)
        #else
        return .failure(RecordingError(message: "Screen recording is not available on this platform."))
        #endif
    }

    /// Stops the recording and saves it to the capture library (Android's `stopManualRecording`).
    ///
    /// - Parameter completion: on the main queue, with the recording, or `nil` if none was
    ///   running or it could not be saved.
    public static func stopRecording(completion: ((ScreenCapture?) -> Void)? = nil) {
        #if canImport(UIKit) && canImport(AVFoundation)
        let stop = {
            guard let store = TestlabSDKCore.shared.deviceStore else {
                completion?(nil)
                return
            }
            ManualRecording.shared.stop(store: store, reason: .requested, completion: completion)
        }
        if Thread.isMainThread { stop() } else { DispatchQueue.main.async(execute: stop) }
        #else
        DispatchQueue.main.async { completion?(nil) }
        #endif
    }

    #if canImport(UIKit) && canImport(AVFoundation)
    /// The start both the API and the overlay use; `source` lets a test feed frames.
    static func startRecording(source: ManualFrameSource?) -> Result<Void, RecordingError> {
        guard Thread.isMainThread else {
            return DispatchQueue.main.sync { startRecording(source: source) }
        }
        guard let store = TestlabSDKCore.shared.deviceStore else {
            return .failure(RecordingError(message: "The SDK is not running."))
        }
        #if canImport(ReplayKit)
        let frames: ManualFrameSource = source ?? DashcamRecorder.shared
        #else
        guard let frames = source else {
            return .failure(RecordingError(message: "Screen recording is not available on this device."))
        }
        #endif
        let limit = TestlabSDKCore.shared.activeConfig?.recordingMaxDuration ?? TestlabSDKConfig.defaultRecordingMaxDuration
        if let reason = ManualRecording.shared.start(
            store: store, source: frames, maxDuration: limit,
            stamp: TestlabSDKCore.shared.captureStamp(),
            screenContext: UserActionCapture.currentScreenContext()
        ) {
            return .failure(RecordingError(message: reason))
        }
        return .success(())
    }
    #endif

    // MARK: - Theme (FR-027e)

    /// The overlay's theme mode in force: the tester's choice, else `config.themeMode` (ios-133).
    public static var themeMode: TestlabSDKThemeMode {
        OverlayThemeStore.mode(config: TestlabSDKCore.shared.activeConfig?.themeMode)
    }

    /// Changes the overlay's theme now, Android's `TestLab.setThemeMode` (1.7.0).
    ///
    /// **It counts as the tester's choice**, as Android's does: it is remembered across launches
    /// and wins over `config.themeMode` from then on, exactly as a tap on the overlay's toggle
    /// would. That is what a host's own "QA settings" screen needs. The overlay repaints at once
    /// if it is up; only its own window is ever styled. Safe from any thread.
    public static func setThemeMode(_ mode: TestlabSDKThemeMode) {
        OverlayThemeStore.chosenMode = mode
        #if canImport(UIKit)
        let apply: () -> Void = { OverlayPresenter.shared.rootController?.setThemeMode(mode) }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
        #endif
    }

    /// The on-device capture library, newest last (FR-043). Captures the SDK took only: a photo a
    /// tester imported into a bug report is that report's evidence, not the library's (ios-104).
    ///
    /// Read-only by design: captures are created by `captureScreenshot()` and removed by the
    /// tester from the overlay. This is the one *read* accessor the contract does publish — the
    /// 2026-08-03 Decision's "no public read API" is about log and traffic records, which are the
    /// overlay's to display; `sdk-public-api.md` lists `TestlabSDK.captures` explicitly.
    public static var captures: [ScreenCapture] {
        (TestlabSDKCore.shared.deviceStore?.captures.all ?? []).filter { $0.source == .sdk }
    }

    // MARK: - Bug reports

    /// Files a bug report **from the device** (ios-075, FR-043/FR-044).
    ///
    /// Filing is the device's; reading and triage are the desktop's — the 2026-09-18 Decision,
    /// which amended `AGENTS.md`'s scope boundary to say so. This is the call that mints the bug
    /// id, and therefore **the answer to ios-024**: `CaptureLibrary.attach(captureId:toBug:)`,
    /// `MediaTransfer`'s `bug_id` frames and FR-044's whole transfer path have existed since
    /// ios-017 with nothing able to name a bug.
    ///
    /// What it does, in order, and the order matters:
    ///
    /// 1. **Snapshots the live buffers**: what led up to the newest attached capture, 30 s of it,
    ///    or up to 5 min capped at Android's numbers (`bugContext`, ios-105, ios-177). Copied *now*, so clearing a tab afterwards cannot empty the
    ///    report, the rule `CrashHistory.record` states for crashes.
    /// 2. **Persists** the report. Durable first, so a host that dies mid-submit has the evidence.
    /// 3. **Attaches** each capture, which also makes it permanently safe from auto-eviction
    ///    (FR-047) and queues its bytes for the desktop (FR-044).
    /// 4. **Streams** the `bug_report` frame if paired. `syncedAt` is stamped when the desktop's
    ///    `ack` names the bug (ios-175); until then, and when unpaired, the report stays in
    ///    `unsynced` and goes out again on the next connection (ios-164).
    ///
    /// - Parameters:
    ///   - sessionId: the session to file against. Defaults to the live one; pass an archived id
    ///     when the tester is reporting on a session they were reviewing, which is why Android
    ///     added the same override.
    ///   - testPlanId: the desktop test plan running when the bug was found (ios-128, 1.4.0).
    ///   - testCaseId: the case in that plan the bug belongs to. Both are the desktop's ids, and
    ///     the overlay fills them from the runner's `runner_state`; a host filing on its own may
    ///     leave them `nil`.
    ///   - completion: called on the main queue with the filed report, or `nil` if the SDK is not
    ///     running. Failures are values here too — filing a bug must not trap in a host app.
    public static func submitBugReport(
        title: String,
        description: String? = nil,
        severity: BugReport.Severity = .p2,
        captureIds: [UUID] = [],
        sessionId: UUID? = nil,
        testPlanId: String? = nil,
        testCaseId: String? = nil,
        completion: ((BugReport?) -> Void)? = nil
    ) {
        fileBugReport(
            title: title, description: description, severity: severity, captureIds: captureIds,
            sessionId: sessionId, testPlanId: testPlanId, testCaseId: testCaseId,
            context: nil, completion: completion
        )
    }

    /// `submitBugReport`, with the diagnostics given rather than read from the live buffers:
    /// a bug filed from a crash carries **the crash's window** (ios-180, Android `c7249d1` hands
    /// the crash's actions, requests and logs to the modal). The live buffers belong to the run
    /// after the crash and say nothing about it. Internal: a host has no crash window to pass.
    static func fileBugReport(
        title: String,
        description: String?,
        severity: BugReport.Severity,
        captureIds: [UUID],
        sessionId: UUID?,
        testPlanId: String?,
        testCaseId: String?,
        context fixedContext: LogWindow?,
        completion: ((BugReport?) -> Void)?
    ) {
        let finish: (BugReport?) -> Void = { report in
            guard let completion = completion else { return }
            DispatchQueue.main.async { completion(report) }
        }
        guard let store = TestlabSDKCore.shared.deviceStore else {
            finish(nil)
            return
        }

        let attachments = store.captures.all.filter { captureIds.contains($0.captureId) }
        let report = BugReport(
            title: title,
            description: description,
            severity: severity,
            deviceId: TestlabSDKCore.shared.deviceId,
            sessionId: sessionId ?? store.sessions.current.sessionId,
            screenContext: currentScreenContext(),
            // `2.4.0 (1420)`, Android's form for a bug (ios-184). Crashes keep the bare build.
            appBuild: HostAppInfo.current.bugReportBuild,
            osVersion: CrashCapture.osVersion,
            captureIds: captureIds,
            context: fixedContext ?? bugContext(
                from: store.live, attachments: attachments,
                sessionId: sessionId ?? store.sessions.current.sessionId
            ),
            // When the tester saw the bug, not when they finished typing about it: the moment of
            // the evidence, which is also where the diagnostics end (ios-123, Android `fe8a047`).
            // With no anchoring evidence it is submit time, as before.
            createdAt: diagnosticsAnchor(for: attachments) ?? Date(),
            testPlanId: testPlanId,
            testCaseId: testCaseId
        )

        store.bugs.record(report)
        // The report before its evidence (ios-163). Attaching is what starts a capture's chunks on
        // their own queue, so attaching first put the bytes on the wire ahead of the bug they
        // belong to, and let the report land between a chunk's control frame and its bytes, which
        // makes the desktop discard those bytes.
        // Synced when the desktop's `ack` names it (ios-175), not when it is sent; an unacked one
        // goes again on the next pairing (ios-164).
        PairingCoordinator.shared.syncBug(report)
        for captureId in captureIds {
            store.captures.attach(captureId: captureId, toBug: report.bugId)
        }
        finish(store.bugs.report(withId: report.bugId) ?? report)
    }

    /// The diagnostics a bug report carries. **One function for the preview and the filed report
    /// alike**, so what the tester reviews is what gets attached. They used to be two, and they
    /// disagreed.
    ///
    /// - **The cutoff (ios-105, Android `23df289`):** the newest in-app capture's `capturedAt`,
    ///   the moment the tester saw the bug, else `now`. A report filed ten minutes later should
    ///   not carry ten minutes of unrelated traffic.
    /// - **Locked to a window before it (ios-177, Android `02664a5`):** per list, the records in
    ///   `[cutoff − 30 s, cutoff]`, all of them. If a list has none there, its records in
    ///   `[cutoff − 5 min, cutoff]`, the newest 30 actions, 30 requests and 50 log lines
    ///   (`BugReport.max*`). Nothing older: a report used to reach back to whatever the buffers
    ///   still held.
    /// - **One session:** records of `sessionId` (or with none), as Android filters on
    ///   `getSessionId()`.
    /// - **In time order.** The failures-first sort is gone, as on Android: a desktop reading the
    ///   window reads it as a sequence.
    /// - **Imports don't count (ios-104):** a photo from the library says nothing about when the
    ///   bug happened, so it never sets the cutoff. A report whose evidence is **only** imports
    ///   gets no diagnostics at all, as on Android: nothing ties this run to that photo. The speed
    ///   dial's auto-evidence screenshot (ios-114) does: it was taken at the tap.
    /// - **Requests, not phase events.** A request is 2–4 `APILogEvent`s; it is in if it *started*
    ///   in the window, with all its phases, and the cap counts requests.
    /// The newest in-app capture's time: where a report's diagnostics end, and since ios-123 its
    /// `createdAt`. `nil` with no capture that says when the bug happened (none, or imports only).
    static func diagnosticsAnchor(for attachments: [ScreenCapture]) -> Date? {
        attachments.filter { $0.source.anchorsDiagnostics }.map(\.capturedAt).max()
    }

    /// Android's primary window before the cutoff.
    static let evidenceWindow: TimeInterval = 30
    /// Android's bounded fallback, for a list with nothing in `evidenceWindow`.
    static let evidenceFallbackWindow: TimeInterval = 5 * 60

    static func bugContext(
        from live: EphemeralLogStore,
        attachments: [ScreenCapture],
        sessionId: UUID? = nil,
        now: Date = Date()
    ) -> LogWindow {
        let inApp = attachments.filter { $0.source.anchorsDiagnostics }
        guard attachments.isEmpty || !inApp.isEmpty else {
            return LogWindow(apiLogEvents: [], appLogEvents: [], userActions: [])
        }
        let cutoff = diagnosticsAnchor(for: attachments) ?? now
        let ofSession: (UUID?) -> Bool = { id in id == nil || sessionId == nil || id == sessionId }

        /// Android's `filterWindow`: the primary window whole, else the fallback's newest `cap`.
        func scoped<T>(_ items: [T], at time: (T) -> Date, cap: Int) -> [T] {
            let ordered = items.map { ($0, time($0)) }
                .filter { $0.1 <= cutoff }
                .sorted { $0.1 < $1.1 }
            let primary = ordered.filter { $0.1 >= cutoff.addingTimeInterval(-evidenceWindow) }
            if !primary.isEmpty { return primary.map(\.0) }
            let fallback = ordered.filter { $0.1 >= cutoff.addingTimeInterval(-evidenceFallbackWindow) }
            return fallback.suffix(cap).map(\.0)
        }

        let events = live.apiLogEvents.filter { ofSession($0.sessionId) }
        let requests = Dictionary(grouping: events, by: \.requestId).values
            .compactMap { phases in phases.map(\.startedAt).min().map { (phases, $0) } }
        let kept = scoped(requests, at: { $0.1 }, cap: BugReport.maxRequests)
        return LogWindow(
            apiLogEvents: kept.flatMap { $0.0 },
            appLogEvents: scoped(
                live.appLogEvents.filter { ofSession($0.sessionId) }, at: \.loggedAt, cap: BugReport.maxLogs
            ),
            userActions: scoped(
                live.userActions.filter { ofSession($0.sessionId) }, at: \.occurredAt, cap: BugReport.maxActions
            )
        )
    }

    /// Bug reports filed on this device, newest first. Published for the same reason `captures`
    /// is: a host with its own reporting flow may want to read what the tester filed.
    public static var bugReports: [BugReport] {
        TestlabSDKCore.shared.deviceStore?.bugs.all ?? []
    }

    private static func currentScreenContext() -> String {
        #if canImport(UIKit)
        return UserActionCapture.currentScreenContext()
        #else
        return "unknown"
        #endif
    }
}

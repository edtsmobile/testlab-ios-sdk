import Foundation

/// The single shared capture core.
///
/// Both integration entry points — UIKit `TestlabSDK.start(config:)` and SwiftUI `.testlabSDK(config:)` —
/// funnel through this one object. That is the whole point of FR-049/FR-049a: dual-host support
/// is *one* implementation with two thin front doors, not two implementations that drift.
/// Anything a host can observe must be decided here, never in an entry point.
///
/// Capture subsystems (`Capture/`, `Transport/`, `Overlay/`) attach to this core in
/// their own features; ios-001 establishes only the seam and the lifecycle.
final class TestlabSDKCore {

    static let shared = TestlabSDKCore()

    /// Guards `startedConfig`. `start` can legitimately be called from a UIKit app delegate and
    /// a SwiftUI `App` initialiser in the same mixed-host process, so it must be safe to race.
    private let lock = NSLock()
    private var startedConfig: TestlabSDKConfig?
    private var store: DeviceStore?
    private var ingress: CaptureIngress?

    private init() {}

    /// The device store, or `nil` before `start`.
    ///
    /// Created at `start` rather than lazily, because its capture-library cap comes from the
    /// host's config (FR-047) — a store built before `start` would silently use the default cap
    /// and ignore what the host asked for.
    var deviceStore: DeviceStore? {
        lock.lock()
        defer { lock.unlock() }
        return store
    }

    /// The one door every capture path records through (TC-003).
    ///
    /// ios-003 left the choice of shared-vs-per-path to the first real caller; ios-004 needs it
    /// shared, because `URLProtocol` subclasses are instantiated by Foundation and have nowhere
    /// to receive an injected one. `nil` before `start`.
    var captureIngress: CaptureIngress? {
        lock.lock()
        defer { lock.unlock() }
        return ingress
    }

    /// Whether automatic capture is paused (FR-027).
    ///
    /// A `let` on the core rather than on the store: it outlives `start`, so a host that pauses
    /// before starting stays paused, and the desktop's `pause_capture` does not race a store being
    /// built. Reset by `resetForTesting`.
    let captureGate = CaptureGate()

    /// Supplies the action a starting record is attributed to (FR-039a). Set by ios-006.
    ///
    /// Weak: the attribution source observes UI and will outlive nothing. A strong reference
    /// here would keep a window observer alive after the host tore it down.
    weak var actionAttributionSource: ActionAttributionSource?

    /// The action current right now, or `nil` → "Unattributed" (FR-039c).
    /// Never treat `nil` as a reason to drop a record.
    var currentActionId: UUID? {
        actionAttributionSource?.currentActionId
    }

    /// True once `start` has been accepted.
    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return startedConfig != nil
    }

    /// The configuration the SDK is actually running with, or `nil` before `start`.
    var activeConfig: TestlabSDKConfig? {
        lock.lock()
        defer { lock.unlock() }
        return startedConfig
    }

    #if canImport(MetricKit) && !targetEnvironment(macCatalyst) && os(iOS)
    private var metricKitDiagnostics: AnyObject?
    #endif

    /// Registers the MetricKit subscriber where the OS can deliver hang diagnostics.
    ///
    /// Reports go through `CrashHistory.record` — the same sink the promoted pending crash uses —
    /// so a hang is browsable beside crashes (FR-038a) with `exception_type: "Hang"` saying which
    /// it is. **Nothing is retro-attributed**: the diagnostic describes an earlier run, so it
    /// carries no session id and an empty log window (see `DiagnosticRecord`).
    private func installDiagnostics(store: DeviceStore) {
        #if canImport(MetricKit) && !targetEnvironment(macCatalyst) && os(iOS)
        guard #available(iOS 14.0, *) else { return }
        // The adapter fills these in from each payload's own metadata; these are only the
        // fallbacks for a diagnostic that reports none.
        let subscriber = MetricKitDiagnostics(
            appBuild: CrashCapture.appBuild, osVersion: ProcessInfo.processInfo.operatingSystemVersionString
        )
        let deviceId = self.deviceId
        subscriber.onDiagnostic = { [weak store] (record: DiagnosticRecord) in
            guard let store = store else { return }
            store.crashes.record(record.crashReport(deviceId: deviceId))
        }
        subscriber.start()
        metricKitDiagnostics = subscriber
        #endif
    }

    private func uninstallDiagnostics() {
        #if canImport(MetricKit) && !targetEnvironment(macCatalyst) && os(iOS)
        if #available(iOS 14.0, *), let subscriber = metricKitDiagnostics as? MetricKitDiagnostics {
            subscriber.stop()
        }
        metricKitDiagnostics = nil
        #endif
    }

    /// Whether the OS-level diagnostic subscriber is running. Test seam: what a test can prove
    /// here is the gate, not a delivery MetricKit schedules on its own (ios-061).
    var isDiagnosticsSubscriberActiveForTesting: Bool {
        #if canImport(MetricKit) && !targetEnvironment(macCatalyst) && os(iOS)
        return metricKitDiagnostics != nil
        #else
        return false
        #endif
    }


    /// Starts capture. Idempotent by contract: a mixed SwiftUI + UIKit host can reach `start`
    /// twice, and "one call is enough" (sdk-public-api.md) means the second is a no-op rather
    /// than a reconfiguration that silently discards the first config.
    ///
    /// - Returns: `true` if this call started the SDK, `false` if it was already running.
    @discardableResult
    func start(config: TestlabSDKConfig) -> Bool {
        lock.lock()
        guard startedConfig == nil else {
            lock.unlock()
            return false
        }
        startedConfig = config
        let newStore = DeviceStore(
            captureLibraryLimitBytes: config.captureLibraryLimitBytes,
            maxSessions: config.maxSessions
        )
        store = newStore
        // Streaming is wired at the ingress, so the exact record buffered on-device is also the
        // one streamed to the desktop (ios-038, TC-003). Unpaired — the normal state — the sink
        // simply does not send.
        ingress = CaptureIngress(
            store: newStore, sink: PairingCoordinator.shared, gate: captureGate
        )
        // Attaching a capture to a Bug is the one thing that sends its bytes anywhere (FR-048).
        newStore.captures.onAttached = { captureId in
            PairingCoordinator.shared.uploadAttachedCapture(captureId)
        }
        lock.unlock()

        // Installed outside the lock, and only after the ingress exists.
        //
        // Both halves matter. `TrafficInterceptor.canInit` checks for the ingress, so a request
        // arriving in the gap would be claimed and then dropped — and `CrashCapture` promotes the
        // previous launch's crash through `deviceStore`, which takes this same lock. Doing that
        // while still holding it deadlocks the host on its own first line of integration.
        //
        // Read the hardware **here**, on the main thread the host calls `start` from (ios-056).
        // The crash frame that carries it is built on the transport queue, where UIKit cannot be
        // touched — see `DeviceInfo.currentIfAvailable`.
        DeviceInfo.captureSnapshot()
        // Crash capture goes first, so a crash during the remaining installs is still caught.
        CrashCapture.install(store: newStore)
        // Before the capture paths, so a session that produces records from its first millisecond
        // still has somewhere to be archived to.
        SessionArchiver.shared.install(store: newStore)
        TrafficCapture.install()
        StandardErrorCapture.shared.start()
        // Additive over that baseline, and only on iOS 15+ — silently nothing below it, because
        // the facade + `stderr` path already satisfies FR-037 at the floor (R12, Delta D1).
        OSLogHostCapture.shared.start()
        UserActionCapture.install()
        // The failures no in-process handler can see — hangs, and crashes the OS reported after
        // the fact (ios-061). iOS 14+ only, and absent rather than inert below it: MetricKit has
        // no hang diagnostic before 14, and a subscriber that can never deliver one is a control
        // FR-050b would call visible-but-inert if it had any surface at all.
        installDiagnostics(store: newStore)

        // The crash dashcam (ios-060). The previous run's last seconds go to the crash that ended
        // it **before** this run records a frame over them: one rename, done here. Compiling them
        // into a video takes about a second, so it happens off main.
        let ring = DashcamRing(
            directory: DashcamRing.defaultDirectory(base: newStore.directory),
            capacity: Int(max(1, config.screenRecordingDuration) * Double(Dashcam.fps))
        )
        let claims = DashcamRing.claimsDirectory(base: newStore.directory)
        Dashcam.claimPreviousRun(store: newStore, ring: ring, claims: claims)
        #if canImport(UIKit)
        // The same for a manual recording the last run was cut off in (FR-045, ios-082): moved
        // aside now, before anything can start a new one into its directory.
        ManualRecording.claimInterrupted(store: newStore)
        #endif
        #if canImport(AVFoundation)
        DispatchQueue.global(qos: .utility).async {
            var made = Dashcam.compileClaims(store: newStore, claims: claims)
            #if canImport(UIKit)
            // A manual recording the last run was cut off in the middle of (FR-045, ios-082).
            made += ManualRecording.recoverClaims(store: newStore)
            #endif
            if !made.isEmpty { Dashcam.onRecordingsCompiled?(made) }
        }
        #endif
        // On by default, the repo owner's choice: the system's permission prompt comes now.
        #if canImport(UIKit) && canImport(ReplayKit)
        if config.enableScreenRecording { DashcamRecorder.shared.start(ring: ring) }
        #endif

        // Last, and only in overlay mode. In `headless` there is no UI at all and capture runs
        // exactly as it does here (FR-027) — which is why this is a separate install rather than
        // a flag read somewhere inside the overlay.
        if config.mode == .overlay {
            OverlayController.install()
        }

        // A return visit needs no QR code at all (FR-026, US2 scenario 7): with a stored endpoint
        // *and* a reconnect credential, the transport reconnects on its own. It returns false and
        // does nothing when this device has never paired — which is the normal case, and the whole
        // overlay works unpaired (US6). Deliberately outside the `.overlay` check: capture and
        // streaming behave identically in `headless`, where there is no scanner to fall back to.
        // A host can opt out (ios-117). That skips only this dial; the stored desktop stays.
        // The redial triggers act only on a connection already waiting to retry, so they start
        // either way (ios-157).
        PairingCoordinator.shared.startRedialTriggers()
        if config.autoReconnectOnLaunch {
            PairingCoordinator.shared.reconnectToLastDesktop()
        }
        return true
    }

    // MARK: - Commands (FR-027, FR-035a)

    /// Carries out a `command` the desktop sent (`device-desktop-ws.md`).
    ///
    /// The policy lives **here**, not in `Transport/`: the transport's job is to read a frame and
    /// hand the payload on, exactly as it does for `test_case_push` (2026-08-10 Decision). Every
    /// action below is something a tester can also do locally, so this is one more caller of the
    /// same code rather than a second, desktop-only path through the SDK.
    ///
    /// - Parameters:
    ///   - bugId: the bug a `request_screenshot` is evidence for (ios-129). Ignored by the others.
    ///   - testCaseId: the case a `request_screenshot` is for. It is stamped on the captures in
    ///     place of the accepted one (ios-134), as Android does.
    func perform(_ command: DesktopCommand, bugId: UUID? = nil, testCaseId: String? = nil) {
        switch command {
        case .pauseCapture:
            captureGate.setPaused(true)
        case .resumeCapture:
            captureGate.setPaused(false)
        case .clearLog:
            // **All three buffers.** `device-desktop-ws.md` gives `command` no tab field, so there
            // is no honest way to clear one — and clearing an arbitrary tab because the SDK had to
            // pick would be worse than clearing what the frame literally says. Raised with the
            // spec owner rather than patched on iOS alone.
            deviceStore?.live.clearAll()
        case .requestScreenshot:
            #if canImport(UIKit)
            // Naming a bug *is* the explicit attach: the desktop asks for evidence for a bug it
            // already has, as Android does (`fc80076`). Both the screenshot and the dashcam's last
            // seconds go to that bug and on to the desktop (FR-044).
            let stamp = captureStamp(testCaseOverride: testCaseId)
            if let bugId = bugId, let store = deviceStore {
                BugEvidenceRequest.fulfil(bugId: bugId, store: store, stamp: stamp)
                return
            }
            // FR-040: someone asked for one *now*. It stays on the device like every other capture
            // — nothing leaves without an explicit attach (FR-048), and this is not one.
            ScreenshotRecorder.capture(
                screenContext: UserActionCapture.currentScreenContext(), stamp: stamp,
                candidateWindows: BugEvidenceRequest.candidateWindowsForTesting
            )
            #else
            TestlabSDK.captureScreenshot()
            #endif
        }
    }

    /// What FR-042 has a capture record about the moment it was taken (ios-134): the recorded
    /// session, and the desktop test case the tester accepted (`test_case_push`), which is also
    /// what Android's `getActiveTestCaseId` reads.
    struct CaptureStamp: Equatable {
        let sessionId: UUID?
        let testCaseId: String?
    }

    /// - Parameter testCaseOverride: a case the desktop named for this capture (`request_screenshot`'s
    ///   `test_case_id`, ios-129), which wins over the accepted one, as on Android.
    func captureStamp(testCaseOverride: String? = nil) -> CaptureStamp {
        CaptureStamp(
            sessionId: deviceStore?.sessions.current.sessionId,
            testCaseId: testCaseOverride ?? PairingCoordinator.shared.activeTestCase?.testCaseId
        )
    }

    /// A stable, copyable identifier for this device (FR-028).
    ///
    /// Deliberately *not* an identity: the desktop treats a device ID as a filtering and routing
    /// control only, with trust resting on a separate short-lived pairing token (FR-020). The SDK
    /// stays unauthenticated and holds no user credential (FR-055).
    private(set) lazy var deviceId: String = {
        let key = "com.testlabsdk.deviceId"
        let defaults = UserDefaults.standard
        if let existing = defaults.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString
        defaults.set(generated, forKey: key)
        return generated
    }()

    /// Test seam: returns the core to its pre-`start` state. Not part of the public API.
    ///
    /// Drops the in-memory store only. Anything already written to disk stays there — which is
    /// what makes this usable to simulate a host-app restart in tests.
    func resetForTesting() {
        lock.lock()
        startedConfig = nil
        store = nil
        ingress = nil
        lock.unlock()

        // Before the uninstalls: a leaked pause would make the *next* test's capture silently do
        // nothing, and it would present as a broken capture path rather than as stale state.
        captureGate.resetForTesting()
        DeviceInfo.resetSnapshotForTesting()

        // Uninstalled outside the lock, mirroring `start`.
        OverlayController.uninstall()
        SessionArchiver.shared.uninstall()
        CrashCapture.uninstall()
        uninstallDiagnostics()
        TrafficCapture.uninstall()
        StandardErrorCapture.shared.stop()
        OSLogHostCapture.shared.stop()
        // Clears `actionAttributionSource` itself — it owns the strong reference this holds
        // weakly, so dropping it here first would just leave a dangling installation.
        UserActionCapture.uninstall()
        #if canImport(UIKit) && canImport(ReplayKit)
        DashcamRecorder.shared.stop()
        #endif
        #if canImport(UIKit)
        ManualRecording.shared.resetForTesting()
        #endif
    }
}

import Foundation

/// The crash dashcam's launch-time half (ios-060): give the previous run's last seconds to the
/// crash that ended it, and turn them into a video.
///
/// The recording half is `DashcamRecorder`. It needs ReplayKit and a device, because ReplayKit
/// delivers nothing on a simulator (EX-001 Finding 3). Everything here is plain files, so it is
/// tested anywhere.
///
/// **Which crash owns a ring.** A run can end three ways: a crash, the app being killed, or the
/// tester closing it. Only a crash owns the ring, and only the crash that happened **at the end of
/// it**: within `claimWindow` after the ring's newest frame. A signal crash's time is only
/// second-precise (`time(2)` is what a handler may call), so a crash up to two seconds *before*
/// the newest frame also counts. A ring with no such crash is discarded, because a video with no
/// crash to explain it is just a recording of the tester, kept for nothing.
enum Dashcam {

    /// Android's `DEFAULT_FPS`.
    static let fps = 10
    static let claimWindow: TimeInterval = 10
    static let claimTolerance: TimeInterval = 2

    /// Called off main when the launch's claimed rings have become videos, so a crash screen that
    /// is already open can show one (ios-125).
    static var onRecordingsCompiled: (([ScreenCapture]) -> Void)?

    /// At start, before the new recording writes a frame. Cheap: a directory listing and, if a
    /// crash owns the ring, one rename.
    ///
    /// - Returns: the crash the ring was given to, if any.
    @discardableResult
    static func claimPreviousRun(store: DeviceStore, ring: DashcamRing, claims: URL) -> UUID? {
        guard let last = ring.lastFrameDate else {
            ring.clear()
            return nil
        }
        let recorded = Set(store.captures.all.map(\.captureId))
        let owner = store.crashes.all.first { crash in
            crash.crashedAt >= last.addingTimeInterval(-claimTolerance)
                && crash.crashedAt <= last.addingTimeInterval(claimWindow)
                && !recorded.contains(crash.crashId)
        }
        guard let crash = owner, ring.claim(for: crash.crashId, claimsDirectory: claims) != nil else {
            ring.clear()
            return nil
        }
        return crash.crashId
    }

    #if canImport(AVFoundation)
    /// Compiles every claimed ring into a `.recording` capture whose id **is the crash's id**,
    /// Android's `captureId = crashId`. So a crash finds its video, and the video its crash, with
    /// no new field on either record. Also picks up a claim a previous launch did not finish.
    ///
    /// Off main, always: about a second per clip on a device.
    ///
    /// - Returns: the captures made.
    @discardableResult
    static func compileClaims(store: DeviceStore, claims: URL, fps: Int = Dashcam.fps) -> [ScreenCapture] {
        let fileManager = FileManager.default
        let pending = ((try? fileManager.contentsOfDirectory(at: claims, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { url in UUID(uuidString: url.lastPathComponent).map { (id: $0, url: url) } }
        var made: [ScreenCapture] = []
        for claim in pending {
            defer { try? fileManager.removeItem(at: claim.url) }
            guard !store.captures.all.contains(where: { $0.captureId == claim.id }),
                  let crash = store.crashes.report(withId: claim.id),
                  let destination = try? store.captures.files.prepareURL(forCaptureId: claim.id, type: .recording)
            else { continue }

            guard case .success(let durationMs) = DashcamCompiler.compile(
                frames: DashcamRing.frames(in: claim.url), fps: fps, to: destination
            ) else {
                try? fileManager.removeItem(at: destination)
                continue
            }
            let size = ((try? fileManager.attributesOfItem(atPath: destination.path))?[.size] as? Int) ?? 0
            let capture = ScreenCapture(
                captureId: crash.crashId,
                type: .recording,
                sessionId: crash.sessionId,
                deviceId: crash.deviceId,
                // What Android puts here: the exception, so the library says which crash it was.
                screenContext: crash.exceptionType,
                appBuild: crash.appBuild,
                capturedAt: crash.crashedAt,
                durationMs: durationMs,
                byteSize: size,
                localPath: destination.path,
                // It ends where the app did, not where a tester stopped it.
                isPartial: true
            )
            do {
                try store.captures.add(capture)
                made.append(capture)
            } catch {
                // The library could not make room (it is full of attached evidence). The bytes
                // have no record, so they go now rather than at the next orphan sweep.
                try? fileManager.removeItem(at: destination)
            }
        }
        return made
    }

    /// The last seconds **now**, as an ephemeral `auto_evidence` recording for a bug report
    /// (ios-127, Android `4920b03`): what the tester was looking at before tapping "Report bug".
    ///
    /// The frames are **copied** on `ringQueue` first, the queue the recorder appends on, because
    /// the ring keeps moving while this compiles and a frame deleted mid-read would tear the clip.
    /// Then it compiles off both queues. No library record: filing the report gives it one, and
    /// backing out deletes it, as for the auto screenshot (ios-114).
    ///
    /// - Parameter completion: on a background queue; `nil` when there was nothing to clip.
    static func exportClip(
        from ring: DashcamRing, on ringQueue: DispatchQueue, store: DeviceStore,
        stamp: TestlabSDKCore.CaptureStamp, screenContext: String, now: Date = Date(), fps: Int = Dashcam.fps,
        completion: @escaping (ScreenCapture?) -> Void
    ) {
        ringQueue.async {
            let fileManager = FileManager.default
            let frames = ring.frames
            guard !frames.isEmpty else { return completion(nil) }
            let staging = fileManager.temporaryDirectory
                .appendingPathComponent("testlabsdk-clip-\(UUID().uuidString)", isDirectory: true)
            try? fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            let copies = frames.compactMap { frame -> URL? in
                let copy = staging.appendingPathComponent(frame.lastPathComponent)
                return (try? fileManager.copyItem(at: frame, to: copy)) != nil ? copy : nil
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let fileManager = FileManager.default
                defer { try? fileManager.removeItem(at: staging) }
                let id = UUID()
                guard let destination = try? store.captures.files.prepareURL(forCaptureId: id, type: .recording),
                      case .success(let durationMs) = DashcamCompiler.compile(frames: copies, fps: fps, to: destination)
                else { return completion(nil) }
                let size = ((try? fileManager.attributesOfItem(atPath: destination.path))?[.size] as? Int) ?? 0
                completion(ScreenCapture(
                    captureId: id, type: .recording, sessionId: stamp.sessionId,
                    desktopTestCaseId: stamp.testCaseId,
                    deviceId: TestlabSDKCore.shared.deviceId, screenContext: screenContext,
                    appBuild: CrashCapture.appBuild, capturedAt: now, durationMs: durationMs,
                    byteSize: size, localPath: destination.path, source: .autoEvidence
                ))
            }
        }
    }
    #endif
}

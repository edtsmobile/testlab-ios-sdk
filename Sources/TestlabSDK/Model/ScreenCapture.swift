import Foundation

/// A screenshot (or, if EX-001 ever concludes, a recording) held in the on-device capture
/// library.
///
/// **Device-durable**, under a capped library; becomes backend-durable only once attached to a
/// Bug. A capture never leaves the device automatically — only on explicit attach or share
/// (FR-048), and only via the paired desktop, never device → backend (FR-044a).
public struct ScreenCapture: Codable, Equatable, Identifiable {

    public enum CaptureType: String, Codable, Equatable {
        case screenshot
        /// A video. Since ios-060 the crash dashcam makes these: the last seconds before a crash,
        /// compiled to MP4 on the next launch, with the crash's id as the capture's id. EX-001
        /// concluded for the dashcam only; manual recording is still gated (ios-082).
        case recording
    }

    /// Drives FR-044a's "pending upload" display, so a Bug shows evidence-in-transit rather
    /// than appearing to have none. Metadata syncs independently of the binary (FR-044b).
    public enum UploadState: String, Codable, Equatable {
        case deviceOnly = "device_only"
        case pending
        case stored
    }

    /// Where a capture came from (ios-104, Android's `source` column, DB v7).
    ///
    /// Only `.sdk` captures are the library. The other two live on a bug report: they are
    /// ephemeral until that report is filed, and filing is the only way they get a record, so
    /// they always have a `bugId`.
    ///
    /// - `imported`: a photo the tester added from their library (ios-104).
    /// - `autoEvidence`: the screenshot taken when the tester tapped "Report bug" in the speed
    ///   dial (ios-114, Android's `4920b03`). Android's raw value, `auto_evidence`, verbatim.
    public enum Source: String, Codable, Equatable {
        case sdk
        case imported
        case autoEvidence = "auto_evidence"

        /// Belongs to a bug report rather than the library, so it has no record until the report
        /// is filed and its bytes go if it is not.
        var isEphemeral: Bool { self != .sdk }

        /// Whether it says when the bug happened, which is what scopes a report's diagnostics
        /// (ios-105). An auto-evidence screenshot does: it was taken at the tap. A photo from the
        /// library does not. Android's cutoff excludes only `imported` too.
        var anchorsDiagnostics: Bool { self != .imported }
    }

    public var id: UUID { captureId }

    public let captureId: UUID
    public let type: CaptureType
    /// The recorded session it was taken in, like a bug report's and a crash's (FR-042).
    public let sessionId: UUID?
    /// The desktop test case the tester had accepted when it was taken (FR-042, ios-134): the
    /// desktop's own id, a string, as `test_case_push` sends it. `nil` outside a test case.
    public let desktopTestCaseId: String?

    /// The pre-1.5.0 field. It was typed `UUID` while desktop test case ids are strings, so
    /// nothing ever set it; it now reads `desktopTestCaseId` when that happens to be a UUID.
    @available(*, deprecated, renamed: "desktopTestCaseId")
    public var testCaseId: UUID? { desktopTestCaseId.flatMap(UUID.init(uuidString:)) }

    /// The eviction guard. A capture with `bugId` set is **never** auto-evicted (FR-047).
    public let bugId: UUID?

    public let deviceId: String
    public let screenContext: String
    public let appBuild: String
    public let capturedAt: Date
    /// Recordings only.
    public let durationMs: Int?
    public let byteSize: Int
    public let localPath: String
    public let uploadState: UploadState
    public let remoteRef: String?
    /// Marks an interrupted recording that was still finalised and retained (FR-045).
    public let isPartial: Bool
    public let source: Source

    /// True when this capture is protected from automatic eviction (FR-047).
    public var isAttachedToBug: Bool { bugId != nil }

    public init(
        captureId: UUID = UUID(),
        type: CaptureType = .screenshot,
        sessionId: UUID? = nil,
        testCaseId: UUID? = nil,
        desktopTestCaseId: String? = nil,
        bugId: UUID? = nil,
        deviceId: String,
        screenContext: String,
        appBuild: String,
        capturedAt: Date = Date(),
        durationMs: Int? = nil,
        byteSize: Int,
        localPath: String,
        uploadState: UploadState = .deviceOnly,
        remoteRef: String? = nil,
        isPartial: Bool = false,
        source: Source = .sdk
    ) {
        self.captureId = captureId
        self.type = type
        self.sessionId = sessionId
        // `testCaseId` stays for source compatibility; the string wins when both are given.
        self.desktopTestCaseId = desktopTestCaseId ?? testCaseId?.uuidString
        self.bugId = bugId
        self.deviceId = deviceId
        self.screenContext = screenContext
        self.appBuild = appBuild
        self.capturedAt = capturedAt
        self.durationMs = durationMs
        self.byteSize = byteSize
        self.localPath = localPath
        self.uploadState = uploadState
        self.remoteRef = remoteRef
        self.isPartial = isPartial
        self.source = source
    }

    enum CodingKeys: String, CodingKey {
        case captureId = "capture_id"
        case type
        case sessionId = "session_id"
        /// The same key as before 1.5.0. A stored UUID was encoded as a string, so it still reads.
        case desktopTestCaseId = "test_case_id"
        case bugId = "bug_id"
        case deviceId = "device_id"
        case screenContext = "screen_context"
        case appBuild = "app_build"
        case capturedAt = "captured_at"
        case durationMs = "duration_ms"
        case byteSize = "byte_size"
        case localPath = "local_path"
        case uploadState = "upload_state"
        case remoteRef = "remote_ref"
        case isPartial = "is_partial"
        case source
    }

    /// Hand-written only for `source`: a library saved before ios-104 has no such key, and every
    /// capture in it was taken by the SDK.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            captureId: try c.decode(UUID.self, forKey: .captureId),
            type: try c.decode(CaptureType.self, forKey: .type),
            sessionId: try c.decodeIfPresent(UUID.self, forKey: .sessionId),
            desktopTestCaseId: try c.decodeIfPresent(String.self, forKey: .desktopTestCaseId),
            bugId: try c.decodeIfPresent(UUID.self, forKey: .bugId),
            deviceId: try c.decode(String.self, forKey: .deviceId),
            screenContext: try c.decode(String.self, forKey: .screenContext),
            appBuild: try c.decode(String.self, forKey: .appBuild),
            capturedAt: try c.decode(Date.self, forKey: .capturedAt),
            durationMs: try c.decodeIfPresent(Int.self, forKey: .durationMs),
            byteSize: try c.decode(Int.self, forKey: .byteSize),
            localPath: try c.decode(String.self, forKey: .localPath),
            uploadState: try c.decode(UploadState.self, forKey: .uploadState),
            remoteRef: try c.decodeIfPresent(String.self, forKey: .remoteRef),
            isPartial: try c.decode(Bool.self, forKey: .isPartial),
            source: try c.decodeIfPresent(Source.self, forKey: .source) ?? .sdk
        )
    }
}

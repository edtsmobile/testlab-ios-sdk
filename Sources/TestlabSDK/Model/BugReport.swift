import Foundation

/// A bug a tester filed **on the device** (ios-073).
///
/// Filing is the device's; reading, triaging and managing are the desktop's — the 2026-09-18
/// Decision, which also amended `AGENTS.md`'s scope boundary. That split is visible in this type:
/// there is a `severity` the tester chooses and a `status` that only ever says `open`, because
/// nothing here moves a bug along.
///
/// **Android's `BugReportEntity`, field for field**, with three deliberate differences where its
/// shape is a Room limitation rather than a decision:
///
/// | Android | here | why |
/// |---|---|---|
/// | `capture_ids` as a JSON `String` | `[UUID]` | Room has no list column; `DurableStore`
///   serialises the record whole, and the wire field is an array anyway (ios-074) |
/// | three JSON `String` columns for breadcrumbs / network / logcat | one `LogWindow` | iOS has
///   had exactly this type since ios-007 — "copies of the three buffers around an event" — and
///   `CrashReport` already carries one. One shape means one reader (ios-079) |
/// | `severity` / `status` as `String` | typed | the same reason `UserAction.ActionType` is typed:
///   the raw values still cross the wire, but nothing in the SDK can invent a fifth severity |
public struct BugReport: Codable, Equatable, Identifiable {

    /// P0 – P3, the frontend's vocabulary. `P2` is the default Android picks, and the one a tester
    /// who does not choose ends up filing.
    public enum Severity: String, Codable, Equatable, CaseIterable {
        case p0 = "P0"
        case p1 = "P1"
        case p2 = "P2"
        case p3 = "P3"

        /// What a tester reads (ios-166, the owner, 2026-10-20). The raw value stays the wire's
        /// and the desktop's word; only the screen, the toast and the shared report say this.
        var label: String {
            switch self {
            case .p0: return "High"
            case .p1: return "Medium"
            case .p2: return "Low"
            case .p3: return "On Hold"
            }
        }
    }

    /// Only `open`. A device files bugs; it does not triage them, so there is no transition here to
    /// get wrong. Typed rather than a bare string so that stays true by construction.
    public enum Status: String, Codable, Equatable {
        case open
    }

    public var id: UUID { bugId }

    public let bugId: UUID
    public let title: String
    public let description: String?
    public let severity: Severity
    public let status: Status
    public let deviceId: String
    /// The session the report was filed *against* — which may be an archived one the tester was
    /// reviewing, not the live one (ios-075 takes an override for exactly that).
    public let sessionId: UUID?
    public let screenContext: String
    public let appBuild: String
    public let osVersion: String
    /// Captures attached to this bug. A capture with a `bugId` is never auto-evicted (FR-047), so
    /// this list is what protects them.
    public let captureIds: [UUID]
    /// The activity around the report — the same type a crash carries, already a copy by
    /// construction so clearing the live buffers cannot empty it.
    public let context: LogWindow
    public let createdAt: Date
    /// When the desktop accepted the `bug_report` frame. `nil` until it has.
    public var syncedAt: Date?
    /// The desktop test plan that was running when the bug was filed, and the case the tester
    /// linked it to (ios-128, Android `fc80076`). The desktop's ids, so strings; `nil` when no run
    /// was active or no case was picked. A report stored before 1.4.0 decodes with both `nil`.
    public let testPlanId: String?
    public let testCaseId: String?

    public init(
        bugId: UUID = UUID(),
        title: String,
        description: String? = nil,
        severity: Severity = .p2,
        status: Status = .open,
        deviceId: String,
        sessionId: UUID? = nil,
        screenContext: String,
        appBuild: String,
        osVersion: String,
        captureIds: [UUID] = [],
        context: LogWindow = LogWindow(apiLogEvents: [], appLogEvents: [], userActions: []),
        createdAt: Date = Date(),
        syncedAt: Date? = nil,
        testPlanId: String? = nil,
        testCaseId: String? = nil
    ) {
        self.bugId = bugId
        self.title = title
        self.description = description
        self.severity = severity
        self.status = status
        self.deviceId = deviceId
        self.sessionId = sessionId
        self.screenContext = screenContext
        self.appBuild = appBuild
        self.osVersion = osVersion
        self.captureIds = captureIds
        self.context = context
        self.createdAt = createdAt
        self.syncedAt = syncedAt
        self.testPlanId = testPlanId
        self.testCaseId = testCaseId
    }

    /// Snake case, matching every other type that crosses the wire.
    enum CodingKeys: String, CodingKey {
        case bugId = "bug_id"
        case title
        case description
        case severity
        case status
        case deviceId = "device_id"
        case sessionId = "session_id"
        case screenContext = "screen_context"
        case appBuild = "app_build"
        case osVersion = "os_version"
        case captureIds = "capture_ids"
        case context
        case createdAt = "created_at"
        case syncedAt = "synced_at"
        case testPlanId = "test_plan_id"
        case testCaseId = "test_case_id"
    }

    /// How much context a report carries, matching Android's `submitBugReport` exactly: the last
    /// 30 actions, the last 30 API logs and the last 50 app-log lines. Applied when the snapshot
    /// is taken (ios-075), not here — a report that already exists is not re-trimmed.
    public static let maxActions = 30
    public static let maxRequests = 30
    public static let maxLogs = 50
}

import Foundation

/// An uncaught exception recorded with the activity around it.
///
/// **Device-durable** — survives host-app restart (FR-035c), unlike the ring-buffered log
/// entities. Sent to the desktop on the *next launch*, not at crash time.
public struct CrashReport: Codable, Equatable, Identifiable {

    public var id: UUID { crashId }

    public let crashId: UUID
    public let deviceId: String
    public let sessionId: UUID?
    public let exceptionType: String
    public let message: String
    public let stackTrace: String
    public let appBuild: String
    public let osVersion: String
    public let crashedAt: Date

    /// The activity around the crash, **copied in at crash time** — never a pointer into the
    /// live ring buffers. This is what makes "clear the log" unable to empty a crash report
    /// afterwards (FR-038, FR-035c). Storing a reference here would be the bug this comment
    /// exists to prevent.
    public let logWindow: LogWindow

    /// Whether a pre-existing host handler was chained to. The SDK must never suppress one —
    /// a host running Crashlytics or Sentry must still receive the crash (FR-038b).
    public let handledByHost: Bool

    public init(
        crashId: UUID = UUID(),
        deviceId: String,
        sessionId: UUID? = nil,
        exceptionType: String,
        message: String,
        stackTrace: String,
        appBuild: String,
        osVersion: String,
        crashedAt: Date = Date(),
        logWindow: LogWindow,
        handledByHost: Bool
    ) {
        self.crashId = crashId
        self.deviceId = deviceId
        self.sessionId = sessionId
        self.exceptionType = exceptionType
        self.message = message
        self.stackTrace = stackTrace
        self.appBuild = appBuild
        self.osVersion = osVersion
        self.crashedAt = crashedAt
        self.logWindow = logWindow
        self.handledByHost = handledByHost
    }

    enum CodingKeys: String, CodingKey {
        case crashId = "crash_id"
        case deviceId = "device_id"
        case sessionId = "session_id"
        case exceptionType = "exception_type"
        case message
        case stackTrace = "stack_trace"
        case appBuild = "app_build"
        case osVersion = "os_version"
        case crashedAt = "crashed_at"
        case logWindow = "log_window"
        case handledByHost = "handled_by_host"
    }
}

/// A point-in-time **copy** of the ring buffers, taken when a crash (or, later, a bug) is
/// recorded. Copies, never references — see `CrashReport.logWindow`.
public struct LogWindow: Codable, Equatable {

    public let apiLogEvents: [APILogEvent]
    public let appLogEvents: [AppLogEvent]
    public let userActions: [UserAction]

    public init(
        apiLogEvents: [APILogEvent],
        appLogEvents: [AppLogEvent],
        userActions: [UserAction]
    ) {
        self.apiLogEvents = apiLogEvents
        self.appLogEvents = appLogEvents
        self.userActions = userActions
    }

    enum CodingKeys: String, CodingKey {
        case apiLogEvents = "api_log_events"
        case appLogEvents = "app_log_events"
        case userActions = "user_actions"
    }
}

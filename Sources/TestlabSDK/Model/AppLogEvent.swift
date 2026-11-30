import Foundation

/// One host-app log line.
///
/// **Ephemeral** — ring-buffered, streamed, clearable, never synced to the backend (FR-035a).
/// `message` is captured verbatim under the same full-fidelity rule as API capture (FR-037b).
public struct AppLogEvent: Codable, Equatable, Identifiable {

    public enum Level: String, Codable, Equatable, CaseIterable {
        case verbose, debug, info, warn, error
    }

    /// Distinguishes what the SDK guarantees from what it can only do best-effort, so a gap in
    /// capture is explainable rather than mysterious (R12).
    public enum Source: String, Codable, Equatable {
        /// `QALog.*` — always captured, parity-guaranteed across iOS and Android.
        case facade
        /// `stderr` / `NSLog` / `print`, plus `OSLogStore` on iOS 15+ — best-effort, within the
        /// documented matched boundary. Never the primary mechanism (Delta D1).
        case platform
    }

    public var id: UUID { logId }

    public let logId: UUID
    /// Nullable → renders as "Unattributed" (FR-039c). Fixed at record start (FR-039a).
    public let actionId: UUID?
    /// Stamped with the live session by `CaptureIngress` when the capture path left it unset
    /// (ios-161), so the desktop files the record under the session it belongs to.
    public internal(set) var sessionId: UUID?
    public let deviceId: String
    public let level: Level
    public let tag: String
    /// Never redacted or truncated in the detail view (FR-037a/037b).
    public let message: String
    public let loggedAt: Date
    public let source: Source

    public init(
        logId: UUID = UUID(),
        actionId: UUID? = nil,
        sessionId: UUID? = nil,
        deviceId: String,
        level: Level,
        tag: String,
        message: String,
        loggedAt: Date = Date(),
        source: Source
    ) {
        self.logId = logId
        self.actionId = actionId
        self.sessionId = sessionId
        self.deviceId = deviceId
        self.level = level
        self.tag = tag
        self.message = message
        self.loggedAt = loggedAt
        self.source = source
    }

    enum CodingKeys: String, CodingKey {
        case logId = "log_id"
        case actionId = "action_id"
        case sessionId = "session_id"
        case deviceId = "device_id"
        case level, tag, message
        case loggedAt = "logged_at"
        case source
    }
}

import Foundation

/// One request-lifecycle event captured from the host app's traffic.
///
/// **Ephemeral** — ring-buffered, streamed live (including the in-progress `started` phase so
/// the desktop shows a request before its response arrives, FR-025), clearable from either
/// side, never synced to the backend (FR-035a).
///
/// Header and body fields are captured verbatim. Length-limited body previews remain previews,
/// but no value is masked, substituted, or omitted for secrecy (TC-003, FR-024).
public struct APILogEvent: Codable, Equatable {

    public enum Phase: String, Codable, Equatable {
        case started
        case bodyCaptured = "body_captured"
        case responseReceived = "response_received"
        case failed
        case completed
    }

    /// Shared across every phase of one request. `requestId` + `phase` is unique (FR-036).
    public let requestId: UUID
    /// Nullable by design — an explicit null renders as "Unattributed" (FR-039c). There is no
    /// third state, and a null must never be dropped. Fixed at record **start** (FR-039a).
    public let actionId: UUID?
    /// Stamped with the live session by `CaptureIngress` when the capture path left it unset
    /// (ios-161), so the desktop files the record under the session it belongs to.
    public internal(set) var sessionId: UUID?
    public let deviceId: String
    public let phase: Phase
    public let method: String
    public let url: String
    public let requestHeaders: [String: String]
    public let requestBodyPreview: String?
    public let statusCode: Int?
    public let responseHeaders: [String: String]?
    public let responseBodyPreview: String?
    public let error: String?
    public let startedAt: Date
    public let durationMs: Int?
    public let responseSizeBytes: Int?

    public init(
        requestId: UUID,
        actionId: UUID? = nil,
        sessionId: UUID? = nil,
        deviceId: String,
        phase: Phase,
        method: String,
        url: String,
        requestHeaders: [String: String] = [:],
        requestBodyPreview: String? = nil,
        statusCode: Int? = nil,
        responseHeaders: [String: String]? = nil,
        responseBodyPreview: String? = nil,
        error: String? = nil,
        startedAt: Date = Date(),
        durationMs: Int? = nil,
        responseSizeBytes: Int? = nil
    ) {
        self.requestId = requestId
        self.actionId = actionId
        self.sessionId = sessionId
        self.deviceId = deviceId
        self.phase = phase
        self.method = method
        self.url = url
        self.requestHeaders = requestHeaders
        self.requestBodyPreview = requestBodyPreview
        self.statusCode = statusCode
        self.responseHeaders = responseHeaders
        self.responseBodyPreview = responseBodyPreview
        self.error = error
        self.startedAt = startedAt
        self.durationMs = durationMs
        self.responseSizeBytes = responseSizeBytes
    }

    enum CodingKeys: String, CodingKey {
        case requestId = "request_id"
        case actionId = "action_id"
        case sessionId = "session_id"
        case deviceId = "device_id"
        case phase, method, url
        case requestHeaders = "request_headers"
        case requestBodyPreview = "request_body_preview"
        case statusCode = "status_code"
        case responseHeaders = "response_headers"
        case responseBodyPreview = "response_body_preview"
        case error
        case startedAt = "started_at"
        case durationMs = "duration_ms"
        case responseSizeBytes = "response_size_bytes"
    }
}

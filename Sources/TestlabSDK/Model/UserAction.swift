import Foundation

/// A tester interaction with the host app, captured automatically.
///
/// **Ephemeral** — ring-buffered, streamed to the desktop, never synced to the backend (FR-035a).
/// This is the grouping key for API and app log events (FR-039).
///
/// There is deliberately no host-facing API to create or label one (FR-039f): detection is
/// entirely SDK-derived, at the `UIWindow.sendEvent` boundary, in ios-006.
public struct UserAction: Codable, Equatable, Identifiable {

    /// `CaseIterable` so the Actions tab's type filter can offer every kind without a second
    /// hand-maintained list of them (ios-066).
    public enum ActionType: String, Codable, Equatable, CaseIterable {
        case tap, longPress = "long_press", swipe, scroll
        case textInput = "text_input", appLaunch = "app_launch"
        case foreground, background
    }

    /// Which source produced `label`, per FR-039i's precedence. Recorded so label quality is
    /// measurable rather than guessed at.
    public enum LabelSource: String, Codable, Equatable {
        case accessibility, text, identifier, positional
    }

    public var id: UUID { actionId }

    public let actionId: UUID
    /// Nullable: capture runs unpaired too, with no session (US6).
    /// Stamped with the live session by `CaptureIngress` when the capture path left it unset
    /// (ios-161), so the desktop files the record under the session it belongs to.
    public internal(set) var sessionId: UUID?
    public let deviceId: String
    public let type: ActionType
    /// Swipe and scroll only.
    public let direction: String?
    /// Never empty (FR-039i).
    public let label: String
    public let labelSource: LabelSource
    public let screenContext: String
    public let occurredAt: Date
    public let causalityWindowMs: Int

    public init(
        actionId: UUID = UUID(),
        sessionId: UUID? = nil,
        deviceId: String,
        type: ActionType,
        direction: String? = nil,
        label: String,
        labelSource: LabelSource,
        screenContext: String,
        occurredAt: Date = Date(),
        causalityWindowMs: Int
    ) {
        self.actionId = actionId
        self.sessionId = sessionId
        self.deviceId = deviceId
        self.type = type
        self.direction = direction
        self.label = label
        self.labelSource = labelSource
        self.screenContext = screenContext
        self.occurredAt = occurredAt
        self.causalityWindowMs = causalityWindowMs
    }

    enum CodingKeys: String, CodingKey {
        case actionId = "action_id"
        case sessionId = "session_id"
        case deviceId = "device_id"
        case type
        case direction
        case label
        case labelSource = "label_source"
        case screenContext = "screen_context"
        case occurredAt = "occurred_at"
        case causalityWindowMs = "causality_window_ms"
    }
}

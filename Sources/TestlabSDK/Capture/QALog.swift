import Foundation

/// The SDK's log facade — the **always-captured** logging path (FR-037, R12).
///
/// Part of the published host API (`sdk-public-api.md`: `QALog.debug/info/warn/error`, mirrored
/// on Android as `QALog.d/i/w/e`).
///
/// Logs written through this facade are captured on both platforms with identical output, which
/// is what the conformance suite asserts. Logs written to the platform's native logger
/// (`NSLog`, `print`) are captured **best-effort** — see `StandardErrorCapture` — and carry
/// `source = .platform` so the boundary is explainable rather than mysterious (Principle II).
///
/// ```swift
/// QALog.info("Checkout started", tag: "Checkout")
/// ```
public enum QALog {

    /// Used when the caller does not supply one. Kept short because it shows in the tag filter.
    public static let defaultTag = "App"

    public static func verbose(_ message: String, tag: String = QALog.defaultTag) {
        record(message, level: .verbose, tag: tag)
    }

    public static func debug(_ message: String, tag: String = QALog.defaultTag) {
        record(message, level: .debug, tag: tag)
    }

    public static func info(_ message: String, tag: String = QALog.defaultTag) {
        record(message, level: .info, tag: tag)
    }

    public static func warn(_ message: String, tag: String = QALog.defaultTag) {
        record(message, level: .warn, tag: tag)
    }

    public static func error(_ message: String, tag: String = QALog.defaultTag) {
        record(message, level: .error, tag: tag)
    }

    /// Records through `CaptureIngress`, preserving the message byte-for-byte (FR-037b, TC-003).
    ///
    /// The message is stored **whole**. API body previews are truncated by contract; app-log
    /// messages are not — FR-037a requires the detail view to show the complete message.
    /// Truncating here would make that requirement unimplementable downstream.
    private static func record(_ message: String, level: AppLogEvent.Level, tag: String) {
        guard let ingress = TestlabSDKCore.shared.captureIngress else { return }

        ingress.record(AppLogEvent(
            // FR-039a: attribution is fixed when the record starts — which, for a log line, is
            // now. Same rule as traffic capture, same single read.
            actionId: TestlabSDKCore.shared.currentActionId,
            deviceId: TestlabSDKCore.shared.deviceId,
            level: level,
            tag: tag,
            message: message,
            source: .facade
        ))
    }
}

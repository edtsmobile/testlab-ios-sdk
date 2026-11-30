import Foundation

/// The frames this SDK sends, per `contracts/device-desktop-ws.md`.
///
/// ## Why frames are encoded explicitly rather than by re-using the entities
///
/// The entities already carry the wire keys `data-model.md` fixes for cross-SDK parity, and for
/// most fields the frame is the entity plus a `"type"`. **`user_action` is not.** The envelope's
/// discriminator is `"type": "user_action"`, while `UserAction` encodes its gesture as `"type"`
/// too — the contract renames the latter to `"action_type"` precisely because they would
/// otherwise collide in one object.
///
/// Embedding entity JSON and stamping a `type` on top would therefore emit one of the two and
/// silently lose the other. So each frame is declared here, with the contract's own key names,
/// and the entity keeps its own encoding for storage and for the `log_window` a crash carries.
enum TransportFrame {

    /// Every message this SDK can send. Raw values are the contract's `type` discriminator.
    enum Kind: String {
        case hello
        case userAction = "user_action"
        case logEvent = "log_event"
        case appLog = "app_log"
        case crashReport = "crash_report"
        case bugReport = "bug_report"
        case heartbeat
        case testCaseResponse = "test_case_response"
        case mediaChunk = "media_chunk"
        case sessionMetadata = "session_metadata"
    }

    /// The capabilities this build advertises (FR-050b): the desktop uses them to show a feature
    /// as unavailable-because-the-SDK-is-older rather than hiding it.
    ///
    /// `screen_recording` is deliberately absent — EX-001 has not concluded, so this build cannot
    /// record and must not claim it can.
    static let capabilities = [
        "api_capture", "app_logs", "crash_capture", "user_actions", "screenshots"
    ]

    // MARK: - Building

    /// The first frame. Exactly one of `pairingToken` / `reconnectCredential` is sent — the
    /// contract requires one or the other, and sending both is a malformed `hello`.
    static func hello(
        deviceId: String,
        osVersion: String,
        displayName: String?,
        pairingToken: String?,
        reconnectCredential: String?,
        hostApp: HostAppInfo = .current
    ) -> [String: Any] {
        var frame: [String: Any] = [
            "type": Kind.hello.rawValue,
            "device_id": deviceId,
            "platform": "iOS",
            "os_version": osVersion,
            "contract_version": ContractVersion.current.description,
            "capabilities": capabilities,
            // 2.2.0 (ios-113): which app and build is streaming. Additive, so a 2.1 desktop
            // ignores them (FR-000d).
            "app_id": hostApp.appId,
            "app_name": hostApp.appName,
            "app_version": hostApp.appVersion,
            "app_build": hostApp.appBuild
        ]
        if let displayName = displayName { frame["display_name"] = displayName }
        // First pairing wins if both are somehow present; a token is single-use and the more
        // specific intent.
        if let token = pairingToken {
            frame["pairing_token"] = token
        } else if let credential = reconnectCredential {
            frame["reconnect_credential"] = credential
        }
        return frame
    }

    static func userAction(_ action: UserAction) -> [String: Any] {
        var frame: [String: Any] = [
            "type": Kind.userAction.rawValue,
            "action_id": action.actionId.wireId,
            // The rename the doc comment above exists for.
            "action_type": action.type.rawValue,
            "label": action.label,
            "label_source": action.labelSource.rawValue,
            "screen_context": action.screenContext,
            "occurred_at": TransportFrame.timestamp(action.occurredAt),
            "causality_window_ms": action.causalityWindowMs
        ]
        // Explicit null, not omitted: the contract lists `direction` as nullable and a desktop
        // reading it must see the difference between "no direction" and "field absent".
        frame["direction"] = action.direction ?? NSNull()
        frame["session_id"] = action.sessionId?.wireId ?? NSNull()
        return frame
    }

    static func logEvent(_ event: APILogEvent) -> [String: Any] {
        var frame: [String: Any] = [
            "type": Kind.logEvent.rawValue,
            "request_id": event.requestId.wireId,
            "phase": event.phase.rawValue,
            "method": event.method,
            "url": event.url,
            "request_headers": event.requestHeaders,
            "started_at": TransportFrame.timestamp(event.startedAt)
        ]
        // `action_id: null` is meaningful — it renders as Unattributed (FR-039c) — and the
        // contract says it must never be dropped. `NSNull` rather than omission is that promise.
        frame["action_id"] = event.actionId?.wireId ?? NSNull()
        frame["session_id"] = event.sessionId?.wireId ?? NSNull()
        frame["request_body_preview"] = event.requestBodyPreview ?? NSNull()
        frame["status_code"] = event.statusCode ?? NSNull()
        frame["response_headers"] = event.responseHeaders ?? NSNull()
        frame["response_body_preview"] = event.responseBodyPreview ?? NSNull()
        frame["error"] = event.error ?? NSNull()
        frame["duration_ms"] = event.durationMs ?? NSNull()
        frame["response_size_bytes"] = event.responseSizeBytes ?? NSNull()
        return frame
    }

    static func appLog(_ event: AppLogEvent) -> [String: Any] {
        var frame: [String: Any] = [
            "type": Kind.appLog.rawValue,
            "log_id": event.logId.wireId,
            "level": event.level.rawValue,
            "tag": event.tag,
            "message": event.message,
            "source": event.source.rawValue,
            "logged_at": TransportFrame.timestamp(event.loggedAt)
        ]
        frame["action_id"] = event.actionId?.wireId ?? NSNull()
        frame["session_id"] = event.sessionId?.wireId ?? NSNull()
        return frame
    }

    /// Sent on the **next launch** after a crash, not at crash time — by then the process is gone.
    ///
    /// ## `device` (ios-056, additive under FR-000d / SC-019)
    ///
    /// ios-055 collected model, screen, RAM and locale and put them in the **shared Markdown
    /// only** — so the one reader who could not answer "which device?" was the desktop, the one
    /// that has every other crash to compare against. This adds them to the wire.
    ///
    /// One nested object rather than six top-level keys: a peer that does not want it ignores a
    /// single key, and a future field lands inside it without widening the frame again.
    ///
    /// **`system_version` is deliberately not here.** The frame already carries `os_version`, read
    /// from the *crash record*; `DeviceInfo` reads the version running **now**, and after an OS
    /// update between the crash and the launch that reports it those two disagree. Sending both
    /// would make the desktop pick, so only the one that was true at crash time is sent.
    ///
    /// **Android does not send this yet** (`WsCrashReportFrame` has the same ten fields it always
    /// had). That is the normal shape of an additive change — one SDK first, the desktop tolerant
    /// of both — and it is recorded in the contract so the gap is visible rather than discovered.
    ///
    /// The default reads the **snapshot** `start` took on the main thread, never the live device:
    /// this function runs on the transport queue (`streamPendingCrashes`), where UIKit is not
    /// safe to touch. `DeviceInfo.currentIfAvailable` carries the reasoning.
    static func crashReport(
        _ report: CrashReport, device: DeviceInfo? = DeviceInfo.currentIfAvailable
    ) -> [String: Any] {
        var frame: [String: Any] = [
            "type": Kind.crashReport.rawValue,
            "crash_id": report.crashId.wireId,
            "exception_type": report.exceptionType,
            "message": report.message,
            "stack_trace": report.stackTrace,
            "app_build": report.appBuild,
            "os_version": report.osVersion,
            "crashed_at": TransportFrame.timestamp(report.crashedAt),
            // The window is a copy taken at crash time (FR-038, FR-035c). Nested entities keep
            // their **own** wire keys here — there is no envelope inside, so nothing collides.
            "log_window": [
                "api": report.logWindow.apiLogEvents.map(logWindowEntry),
                "app": report.logWindow.appLogEvents.map(logWindowEntry),
                "actions": report.logWindow.userActions.map(logWindowEntry)
            ]
        ]
        frame["session_id"] = report.sessionId?.wireId ?? NSNull()
        // **Omitted, not null, when there is no device to read** — off device, in a unit test, or
        // from an SDK build that predates ios-056. All three look identical to the desktop, and
        // all three mean the same thing: nothing is claimed about the hardware.
        if let device = device {
            frame["device"] = [
                "model": device.model,
                "system_name": device.systemName,
                "screen_resolution": device.screenResolution,
                "screen_scale": device.screenScale,
                "total_memory": device.totalMemory,
                "locale": device.locale
            ]
        }
        return frame
    }

    /// A bug a tester filed on the device (ios-074).
    ///
    /// **Field for field with Android's `WsBugReportFrame`**, which is what makes one desktop
    /// handler serve both SDKs. Additive under FR-000d — a peer that does not know `bug_report`
    /// ignores the type, which is why this needs no major bump even though it is a new message.
    ///
    /// **Metadata only, deliberately.** The report's `context` — the breadcrumbs, traffic and
    /// logs around it — stays on the device, exactly as Android keeps its three summary columns in
    /// Room and sends none of them. The desktop asked for a bug, not for a second copy of a
    /// window it already receives frame by frame; and `crash_report` carries a window only because
    /// a crash's buffers die with the process, which is not true here.
    ///
    /// **It names the app, as `hello` does** (ios-184, Android `585ae24`): a desktop showing bugs
    /// from several apps on one device can say which. Read at send time from the running host,
    /// like Android's `HostAppInfo.resolve`, so a re-send after an update names the app as it is.
    static func bugReport(_ report: BugReport, hostApp: HostAppInfo = .current) -> [String: Any] {
        var frame: [String: Any] = [
            "type": Kind.bugReport.rawValue,
            "bug_id": report.bugId.wireId,
            "title": report.title,
            "severity": report.severity.rawValue,
            "status": report.status.rawValue,
            "device_id": report.deviceId,
            "screen_context": report.screenContext,
            "app_build": report.appBuild,
            "app_id": hostApp.appId,
            "app_name": hostApp.appName,
            "app_version": hostApp.appVersion,
            "os_version": report.osVersion,
            "created_at": TransportFrame.timestamp(report.createdAt),
            "capture_ids": report.captureIds.map { $0.wireId },
            // The report's diagnostics, so the desktop has the context without asking (ios-123,
            // Android `fe8a047`). Same keys and entries as `crash_report`'s window: Android routes
            // both through one `parseLogWindow`, so one desktop reader serves both frames.
            "log_window": [
                "api": report.context.apiLogEvents.map(logWindowEntry),
                "app": report.context.appLogEvents.map(logWindowEntry),
                "actions": report.context.userActions.map(logWindowEntry)
            ]
        ]
        // Explicit `null`s, like `crash_report`'s `session_id`: a missing key and a null one are
        // different answers, and "no description" is a fact about the report rather than a field
        // that failed to encode.
        frame["description"] = report.description ?? NSNull()
        frame["session_id"] = report.sessionId?.wireId ?? NSNull()
        // The run it was filed during (ios-128, Android `fc80076`); null when none was linked.
        frame["test_plan_id"] = report.testPlanId ?? NSNull()
        frame["test_case_id"] = report.testCaseId ?? NSNull()
        return frame
    }

    /// A session's name, for the desktop's Log Inspector (ios-185, contract 2.3.0, Android
    /// `bf8bc48`). Sent when the tester renames a session and, on `paired`, for every session they
    /// have named; the desktop sends the same frame back when its operator renames one.
    static func sessionMetadata(sessionId: UUID, name: String) -> [String: Any] {
        ["type": Kind.sessionMetadata.rawValue, "session_id": sessionId.wireId, "name": name]
    }

    /// The control frame that precedes a capture's binary chunk (FR-044, R16).
    ///
    /// JSON then bytes, as the contract specifies — **not** base64 inside the JSON, which R16
    /// rejected: it inflates the payload by a third and re-couples the binary to the record path
    /// that FR-044b keeps independent.
    static func mediaChunk(
        captureId: UUID,
        bugId: UUID,
        offset: Int,
        chunkSize: Int,
        totalSize: Int,
        contentType: String,
        sha256: String
    ) -> [String: Any] {
        [
            "type": Kind.mediaChunk.rawValue,
            "capture_id": captureId.wireId,
            "bug_id": bugId.wireId,
            "offset": offset,
            "chunk_size": chunkSize,
            "total_size": totalSize,
            "content_type": contentType,
            // The digest of the **whole object**, repeated on every chunk so the desktop can
            // verify without waiting to be told which chunk is last.
            "sha256": sha256
        ]
    }

    /// The tester's answer to a `test_case_push` (FR-012a).
    ///
    /// Sent for a **Decline** as well as an Accept: the desktop is waiting on a person, and silence
    /// is indistinguishable from a device that never got the push.
    static func testCaseResponse(testCaseId: String, accepted: Bool) -> [String: Any] {
        [
            "type": Kind.testCaseResponse.rawValue,
            "test_case_id": testCaseId,
            "accepted": accepted
        ]
    }

    static func heartbeat(at date: Date = Date()) -> [String: Any] {
        ["type": Kind.heartbeat.rawValue, "ts": TransportFrame.timestamp(date)]
    }

    /// Entities inside a crash's `log_window`, encoded with their own `Codable` keys.
    private static func logWindowEntry<T: Encodable>(_ value: T) -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        // Each id in the lower case the live frames carry (ios-163): the desktop merges a report's
        // window with its own copy of the stream by `request_id` / `log_id`, so a case that
        // differed would list every record twice. `device_id` is not a record id and keeps its form.
        for (key, raw) in object where key.hasSuffix("_id") && key != "device_id" {
            if let text = raw as? String, let id = UUID(uuidString: text) { object[key] = id.wireId }
        }
        return object
    }

    // MARK: - Serialising

    /// - Returns: the JSON text to send, or `nil` if the frame cannot be serialised.
    ///
    /// `.sortedKeys` because dictionary order is not stable and the
    /// conformance suite compares frames byte-for-byte against Android, and dictionary order is
    /// not stable.
    static func json(_ frame: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(frame),
              let data = try? JSONSerialization.data(withJSONObject: frame, options: [.sortedKeys])
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// ISO-8601, matching every other timestamp on this wire.
    static func timestamp(_ date: Date) -> String {
        iso8601.string(from: date)
    }

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

/// A frame received from the desktop.
///
/// Unknown `type`s and unknown fields are **ignored silently** (FR-000d) — that is what lets a
/// newer desktop talk to this SDK without either end erroring. So this parses only what it acts
/// on and reports everything else as `.ignored`, never as a failure.
/// What the desktop can ask this device to do — `device-desktop-ws.md`'s `command` frame
/// (FR-027, FR-035a).
///
/// Raw values are the wire's, verbatim. A `command` carrying an action outside this set is
/// `ignored`, like any unknown frame (FR-000d): a newer desktop must be able to talk to an older
/// SDK without either end failing.
enum DesktopCommand: String, Equatable, CaseIterable {
    case pauseCapture = "pause_capture"
    case resumeCapture = "resume_capture"
    case clearLog = "clear_log"
    case requestScreenshot = "request_screenshot"
}

enum InboundFrame: Equatable {

    case paired(reconnectCredential: String?, contractVersion: String?, capabilities: [String])
    case nack(reason: String)
    /// `crash_id` / `bug_id` name what the desktop filed (ios-175, Android `0560c3d`; the desktop
    /// sends both). A plain `{ "type": "ack" }` carries neither.
    case ack(crashId: UUID? = nil, bugId: UUID? = nil)
    /// The desktop started a test case and wants an explicit answer (FR-012a).
    case testCasePush(PushedTestCase)
    /// The desktop asked this device to do something (FR-027, FR-035a).
    ///
    /// `bugId` and `testCaseId` are optional and additive (Android `fc80076`, ios-129): a
    /// `request_screenshot` that names a bug is evidence for that bug. A `bug_id` that is not a
    /// UUID cannot name a bug this SDK filed, so it reads as absent and the screenshot is still
    /// taken, as a plain request.
    case command(DesktopCommand, bugId: UUID? = nil, testCaseId: String? = nil)
    /// What the desktop's test plan runner is doing (ios-128, Android `fc80076`).
    case runnerState(RunnerState)
    /// How many bytes of a capture the desktop now holds (ios-168): its answer to every chunk.
    /// `offset` is the file it has, which is 0 again after a checksum failure.
    case mediaChunkAck(captureId: UUID, offset: Int, totalSize: Int)
    /// The desktop renamed a session (ios-185, contract 2.3.0). An id that is not a UUID cannot
    /// name a session this SDK recorded, so the frame is ignored.
    case sessionMetadata(sessionId: UUID, name: String)
    /// A known-but-unhandled or entirely unknown message. Never an error.
    case ignored(type: String?)

    static func parse(_ text: String) -> InboundFrame {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            // Malformed frames are discarded, not fatal (contract: "discard + record
            // diagnostic; not shown as valid data").
            return .ignored(type: nil)
        }

        switch object["type"] as? String {
        case "paired":
            return .paired(
                reconnectCredential: object["reconnect_credential"] as? String,
                contractVersion: object["contract_version"] as? String,
                capabilities: object["capabilities"] as? [String] ?? []
            )
        case "nack":
            return .nack(reason: object["reason"] as? String ?? "unspecified")
        case "ack":
            return .ack(
                crashId: (object["crash_id"] as? String).flatMap(UUID.init(uuidString:)),
                bugId: (object["bug_id"] as? String).flatMap(UUID.init(uuidString:))
            )
        case "test_case_push":
            // An unreadable push is indistinguishable from an unknown message type, and both are
            // ignored rather than errors (FR-000d).
            guard let testCase = PushedTestCase.parse(object) else {
                return .ignored(type: "test_case_push")
            }
            return .testCasePush(testCase)
        case "runner_state":
            return .runnerState(RunnerState.parse(object))
        case "command":
            // An action this SDK does not know is exactly as ignorable as a frame type it does not
            // know — and reporting it as a malformed frame would make every desktop feature added
            // after this build look like a device fault.
            guard let raw = object["action"] as? String,
                  let command = DesktopCommand(rawValue: raw)
            else { return .ignored(type: "command") }
            return .command(
                command,
                bugId: (object["bug_id"] as? String).flatMap(UUID.init(uuidString:)),
                testCaseId: object["test_case_id"] as? String
            )
        case "media_chunk_ack":
            guard let captureId = (object["capture_id"] as? String).flatMap(UUID.init(uuidString:)),
                  let offset = object["offset"] as? Int, offset >= 0,
                  let totalSize = object["total_size"] as? Int
            else { return .ignored(type: "media_chunk_ack") }
            return .mediaChunkAck(captureId: captureId, offset: offset, totalSize: totalSize)
        case "session_metadata":
            guard let sessionId = (object["session_id"] as? String).flatMap(UUID.init(uuidString:)),
                  let name = object["name"] as? String
            else { return .ignored(type: "session_metadata") }
            return .sessionMetadata(sessionId: sessionId, name: name)
        case let other:
            return .ignored(type: other)
        }
    }
}

extension UUID {
    /// A record id as it goes on the wire: **lower case**, as Android's `UUID.toString()` writes it
    /// (ios-163). The desktop and the backend compare ids as strings, and the desktop lists a bug's
    /// captures by the bug id the backend hands back, so an upper-case id from this SDK alone was
    /// one that might never match. Parsing back (`UUID(uuidString:)`) accepts either case. The
    /// device id is not one of these: it is the desktop's key for the paired device, unchanged.
    var wireId: String { uuidString.lowercased() }
}

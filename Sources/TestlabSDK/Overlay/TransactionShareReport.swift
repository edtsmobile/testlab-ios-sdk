import Foundation

/// One HTTP transaction as a Markdown report, for pasting into a ticket (ios-085).
///
/// **The cURL and this are not the same artefact, and that is the whole point.** Since ios-010 the
/// detail screen could export a request as a cURL command — which is what you want when you are
/// going to *replay* it. What a tester attaches to a bug is different: the status, the timing, both
/// header sets, both bodies, and which action the request belongs to, as one thing a reader can
/// scroll. Android split the same way (`HttpTransactionFormatter` for the share, `CurlCommandFormatter`
/// inside it), and iOS shipped only half of it.
///
/// Sections and their order match Android's formatter, so a transaction pasted from either SDK
/// reads the same in the same issue tracker. Timestamps come from `SharedReportFormat`, which
/// ios-088 made the single answer for all three shared reports.
///
/// UIKit-free, so the whole format is covered by the fast macOS suite.
enum TransactionShareReport {

    /// Shared with `CrashShareReport` rather than re-declared: two Markdown reports from the same
    /// SDK that render the same instant differently is exactly the drift ios-088 exists to settle.
    static var defaultDateFormatter: DateFormatter { SharedReportFormat.timestamp }

    /// **One implementation, three call sites.** `RecordDetailView` and `InspectorRows` each had a
    /// byte-identical private copy; a report that disagreed with the screen it was shared from
    /// would be a defect nobody would think to look for.
    static func byteCount(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }

    /// - Parameters:
    ///   - actionLabel: what the detail screen's Action row shows (ios-049) — resolved by the
    ///     caller, because this type stays a pure formatter with no way to reach a store. `nil`
    ///     falls back to the raw `actionId`, which is still what the desktop correlates on.
    ///   - session: the session's **name**, same contract as `CrashShareReport`.
    static func build(
        request: TrafficRequest,
        actionLabel: String? = nil,
        session: String? = nil,
        dateFormatter: DateFormatter = TransactionShareReport.defaultDateFormatter
    ) -> String {
        let status = request.outcome.statusCode.map(String.init) ?? "ERR"
        var out = "# HTTP Transaction: \(request.method.uppercased()) \(request.url) [\(status)]\n\n"

        out += "## Metadata\n"
        out += "- **Timestamp**: \(dateFormatter.string(from: request.startedAt))\n"
        // Omitted rather than printed as `0 ms`, which Android does and which reads as "instant"
        // for a request that is still in flight — the one case where the field is genuinely absent.
        if let duration = request.durationMs { out += "- **Duration**: \(duration) ms\n" }
        out += "- **Status Code**: \(status)\n"
        if let size = request.responseSizeBytes {
            out += "- **Response Size**: \(byteCount(size))\n"
        }
        out += "- **Request ID**: `\(request.requestId.uuidString)`\n"
        if let session = session, !session.isEmpty {
            out += "- **Session**: `\(session)`\n"
        }
        if let label = actionLabel, !label.isEmpty {
            out += "- **Originating Action**: \(label)\n"
        } else if let actionId = request.actionId {
            out += "- **Action ID**: `\(actionId.uuidString)`\n"
        }
        out += "\n"

        out += "## 1. Request\n"
        out += "### cURL\n```bash\n\(CurlCommand.build(for: request, body: TestlabSDKCore.shared.deviceStore?.binaryBodies.text(forRequestId: request.requestId, part: .request)))\n```\n\n"
        out += headerBlock("Request Headers", request.requestHeaders)
        out += bodyBlock("Request Body", request.requestBodyPreview)

        out += "## 2. Response\n"
        out += "- **Status**: \(status)\n"
        if let error = request.error, !error.isEmpty {
            out += "- **Error**: `\(error)`\n"
        }
        out += "\n"
        out += headerBlock("Response Headers", request.responseHeaders)
        out += bodyBlock("Response Body", request.responseBodyPreview)

        return out
    }

    /// Sorted by name, because `[String: String]` has no order and an unordered report cannot be
    /// diffed against the same request captured twice.
    private static func headerBlock(_ title: String, _ headers: [String: String]?) -> String {
        guard let headers = headers, !headers.isEmpty else { return "" }
        let lines = headers.sorted { $0.key.lowercased() < $1.key.lowercased() }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
        return "### \(title)\n```http\n\(lines)\n```\n\n"
    }

    /// Pretty-printed when it is JSON, using the same beautifier the Response tab shows (ios-048),
    /// and fenced as `json` so a tracker highlights it. A body that is not JSON is fenced plainly
    /// rather than guessed at.
    private static func bodyBlock(_ title: String, _ body: String?) -> String {
        guard let body = body, !body.isEmpty else { return "" }
        if JSONBeautifier.looksLikeJSON(body) {
            return "### \(title)\n```json\n\(JSONBeautifier.pretty(body))\n```\n\n"
        }
        return "### \(title)\n```\n\(body)\n```\n\n"
    }
}

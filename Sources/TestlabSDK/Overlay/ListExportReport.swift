import Foundation

/// The list that is on screen, as shareable text (ios-086).
///
/// Everything this SDK could share was **one record at a time** — a cURL (ios-010), a crash
/// (ios-055), a capture, and since ios-085 a transaction. What a tester actually wants at the end
/// of a run is the run: the twelve failed calls they just filtered down to, in one paste. Android
/// hangs the same thing off its traffic and app-log toolbars (`TrafficSummaryFormatter`,
/// `AppLogExportFormatter`).
///
/// **What is exported is what is on screen** — the filtered, searched, sorted list, not the buffer
/// behind it. A tester who narrowed to `status:5xx` and then shared the whole buffer anyway would
/// be pasting something they never looked at. The header says so out loud when the two differ,
/// because a filtered list pasted into a ticket with no note is a trap: it reads as *everything
/// that happened*.
///
/// UIKit-free, so the format is covered by the fast macOS suite.
enum ListExportReport {

    /// Shared with the other two reports rather than re-declared — ios-088 settled the format for
    /// all three at once.
    static var defaultDateFormatter: DateFormatter { SharedReportFormat.timestamp }

    /// `[timestamp] METHOD url -> STATUS (duration, size)`, Android's shape.
    static func traffic(
        _ requests: [TrafficRequest],
        total: Int,
        narrowed: Bool,
        dateFormatter: DateFormatter = ListExportReport.defaultDateFormatter
    ) -> String {
        body(title: "Network", noun: "requests", shown: requests.count, total: total, narrowed: narrowed) {
            requests.map { request in
                let status = request.outcome.statusCode.map(String.init) ?? "ERR"
                // Android prints `0ms` for a request with no duration; omitted here for the same
                // reason as ios-085 — the one case where the field is genuinely absent should not
                // read as "instant".
                var trailing: [String] = []
                if let duration = request.durationMs { trailing.append("\(duration)ms") }
                if let size = request.responseSizeBytes {
                    trailing.append(TransactionShareReport.byteCount(size))
                }
                let suffix = trailing.isEmpty ? "" : " (\(trailing.joined(separator: ", ")))"
                return "[\(dateFormatter.string(from: request.startedAt))] "
                    + "\(request.method.uppercased()) \(request.url) -> \(status)\(suffix)"
            }
        }
    }

    /// `[timestamp] [LEVEL] [tag] (source): message`, Android's shape.
    static func logs(
        _ logs: [AppLogEvent],
        total: Int,
        narrowed: Bool,
        dateFormatter: DateFormatter = ListExportReport.defaultDateFormatter
    ) -> String {
        body(title: "Logs", noun: "lines", shown: logs.count, total: total, narrowed: narrowed) {
            logs.map { log in
                "[\(dateFormatter.string(from: log.loggedAt))] `[\(log.level.rawValue.uppercased())]` "
                    + "`[\(log.tag)]` (\(log.source.rawValue)): \(log.message)"
            }
        }
    }

    /// The header, then the lines. An empty list still produces the header — the caller decides
    /// whether an empty export is worth presenting, and "Network — 0 of 48 requests (filtered)"
    /// is a meaningful thing to read when a filter turns out to match nothing.
    private static func body(
        title: String, noun: String, shown: Int, total: Int, narrowed: Bool,
        lines: () -> [String]
    ) -> String {
        let count = narrowed && shown != total ? "\(shown) of \(total) \(noun) (filtered)"
                                               : "\(shown) \(noun)"
        let header = "# \(title): \(count)"
        let rendered = lines()
        return rendered.isEmpty ? header : header + "\n\n" + rendered.joined(separator: "\n")
    }
}

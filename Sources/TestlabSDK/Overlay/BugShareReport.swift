import Foundation

/// A filed bug as a Markdown report, for pasting into a ticket (ios-079).
///
/// The third artefact to leave this SDK as Markdown, after `CrashShareReport` (ios-055) and
/// `TransactionShareReport` (ios-085) — and it follows the line format ios-088 settled for all
/// three: plain headings, ISO-8601 UTC with milliseconds from `SharedReportFormat`.
///
/// **Android's section set and order**, from `BugReportMarkdownFormatter`: a titled heading
/// carrying the severity, the description, a metadata table, the steps that led to it, the traffic,
/// and the logs. Two of its sections are rendered as *tables* rather than lists, and that is worth
/// keeping — a bug pasted into a tracker is read by someone comparing rows, not following a
/// narrative.
///
/// UIKit-free, so the whole format is covered by the fast macOS suite.
enum BugShareReport {

    static func build(
        bug: BugReport,
        dateFormatter: DateFormatter = SharedReportFormat.timestamp
    ) -> String {
        var out = "# [\(bug.severity.label)] \(bug.title)\n\n"

        if let description = bug.description, !description.isEmpty {
            out += "## Description\n\(description)\n\n"
        }

        out += "## Bug Metadata\n"
        out += "| Field | Value |\n|---|---|\n"
        out += "| **Bug ID** | `\(bug.bugId.uuidString)` |\n"
        out += "| **Severity** | `\(bug.severity.label)` |\n"
        out += "| **Status** | `\(bug.status.rawValue)` |\n"
        out += "| **Screen Context** | `\(bug.screenContext)` |\n"
        out += "| **App Build** | `\(bug.appBuild)` |\n"
        out += "| **OS Version** | `\(bug.osVersion)` |\n"
        out += "| **Device ID** | `\(bug.deviceId)` |\n"
        out += "| **Reported At** | `\(dateFormatter.string(from: bug.createdAt))` |\n"
        // Attached captures are named rather than counted: "2 attachments" tells whoever picks the
        // ticket up nothing they can act on, and the ids are what the desktop matches them by.
        if !bug.captureIds.isEmpty {
            out += "| **Captures** | \(bug.captureIds.map { "`\($0.uuidString)`" }.joined(separator: ", ")) |\n"
        }
        out += "\n"

        let actions = bug.context.userActions
        if !actions.isEmpty {
            out += "## Steps to Reproduce (User Actions)\n"
            // **Numbered**, unlike the crash report's bulleted list. These are steps a reader is
            // meant to repeat in order; a crash's are evidence of what already happened.
            for (index, action) in actions.enumerated() {
                out += "\(index + 1). `[\(dateFormatter.string(from: action.occurredAt))]` "
                out += "**\(action.type.rawValue.uppercased())** \(action.label) "
                out += "(\(action.screenContext))\n"
            }
            out += "\n"
        }

        let requests = RequestFolder.fold(bug.context.apiLogEvents)
        if !requests.isEmpty {
            out += "## Recent Network Calls\n"
            out += "| Method | Status | Duration | URL | Error |\n|---|---|---|---|---|\n"
            for request in requests {
                let status = request.outcome.statusCode.map(String.init) ?? "FAILED"
                let duration = request.durationMs.map { "\($0)ms" } ?? "-"
                // A newline inside a cell breaks the table it is in, and a long error buries the
                // row — Android truncates at 50 for the same reason.
                let error = request.error.map {
                    String($0.replacingOccurrences(of: "\n", with: " ").prefix(50))
                } ?? "-"
                out += "| `\(request.method.uppercased())` | `\(status)` | `\(duration)` | "
                out += "`\(request.url)` | \(error) |\n"
            }
            out += "\n"
        }

        let logs = bug.context.appLogEvents
        if !logs.isEmpty {
            out += "## App Logs\n```\n"
            for log in logs {
                let level = log.level.rawValue.prefix(1).uppercased()
                out += "[\(dateFormatter.string(from: log.loggedAt))] \(level)/\(log.tag): \(log.message)\n"
            }
            out += "```\n\n"
        }

        return out
    }
}

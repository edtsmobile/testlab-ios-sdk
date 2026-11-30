import Foundation

/// A crash as a Markdown diagnostic report, for sharing into a ticket or a chat (ios-055).
///
/// **Android's sections, in Android's order** — today that is `CrashDiagnosticFormatter`, which
/// `CrashBottomSheetContent.shareCrashReport` now delegates to. A crash pasted from either SDK
/// carries the same six sections in the same sequence, so a ticket template reads either one top
/// to bottom. Where iOS has no counterpart for a field the line is dropped rather than filled with
/// a placeholder.
///
/// **Byte-for-byte on the headings and the line shapes since ios-088**, including the ISO-8601
/// timestamp that leads every list line. What remains different is the *field set*, and each
/// difference is deliberate and noted at its line: no thread name (a signal handler cannot safely
/// read one), plus App Build and Host Handler, which Android does not collect.
///
/// UIKit-free, so the whole format is covered by the fast macOS suite.
enum CrashShareReport {

    /// Android takes 15 actions, 20 requests and 30 logs. Matched — a share is a summary that has
    /// to survive being pasted into a comment box, and the full window is already on the desktop.
    static let maxActions = 15
    static let maxRequests = 20
    static let maxLogs = 30

    /// - Parameter session: what to call the run this crash belongs to — its **name**, which for
    ///   an unrenamed session is its start time (`Session 2026-09-08 16:45:05`). Resolved by the
    ///   caller from `SessionStore`, the same way ios-049 resolves an action: this type stays a
    ///   pure formatter with no way to reach a store.
    ///
    ///   Android needs no such lookup — its `sessionId` *is* `System.currentTimeMillis()`, so one
    ///   value serves as both identity and date. iOS keeps a UUID (unique across devices, which a
    ///   millisecond is not) and reads the time off the session instead.
    static func build(
        crash: CrashReport,
        device: DeviceInfo?,
        session: String? = nil,
        dateFormatter: DateFormatter = CrashShareReport.defaultDateFormatter
    ) -> String {
        var out = "# Test Lab Crash Diagnostic Report\n\n"

        out += "## Crash Details\n"
        out += "- **Exception Class**: `\(crash.exceptionType)`\n"
        out += "- **Message**: `\(crash.message)`\n"
        // Android prints a thread name; iOS's crash record has none — the signal handler cannot
        // safely read one, and inventing "main" would be a guess in a diagnostic report. Dropped
        // rather than faked.
        if let sessionId = crash.sessionId {
            // The session's name, which is a timestamp unless the tester renamed it. The raw id is
            // the fallback rather than the default: it is meaningless to whoever picks the ticket
            // up, and only useful when the session is gone from the device — in which case it is
            // still what the desktop matches on.
            out += "- **Session**: `\(session ?? sessionId.uuidString)`\n"
        }
        out += "- **Date**: `\(dateFormatter.string(from: crash.crashedAt))`\n"
        out += "- **App Build**: `\(crash.appBuild)`\n"
        // Whether the host's own reporter also saw it (FR-038b). Not in Android's format, and the
        // first question anyone chasing a crash that Crashlytics missed will ask.
        out += "- **Host Handler**: `\(crash.handledByHost ? "chained" : "none installed")`\n\n"

        if let device = device {
            out += "## Device Info\n"
            out += "- **Model**: `\(device.model)`\n"
            out += "- **OS**: `\(device.systemName) \(crash.osVersion)`\n"
            out += "- **Screen**: `\(device.screenResolution) (\(device.screenScale))`\n"
            out += "- **RAM / Locale**: `\(device.totalMemory) / \(device.locale)`\n\n"
        }

        // The **whole** stack trace, never the two lines the detail card shows. A truncated trace
        // in a shared report is worse than none: it looks complete.
        out += "### Stack Trace\n```\n\(crash.stackTrace)\n```\n\n"

        // **Between the trace and the traffic, which is where Android puts it.** The actions were
        // always in the window — `LogWindow.userActions` has carried them since the crash window
        // existed — and were the one buffer this report never read. What a tester writes in a
        // ticket by hand ("tapped Pay, then it died") is exactly this list.
        let actions = crash.logWindow.userActions
        if !actions.isEmpty {
            out += "## Pre-Crash User Actions (\(actions.count))\n"
            for action in actions.prefix(maxActions) {
                // `label` not `actionId` — the ios-049 rule, for the same reason: a UUID in a
                // ticket tells the person reading it nothing. Android prints the raw type where
                // iOS's sibling sections use a bracketed code, so the code style wins here: a
                // report whose three list sections read three different ways is harder to scan
                // than one that diverges from Android in the same way it already does.
                out += "- [\(dateFormatter.string(from: action.occurredAt))] "
                    + "`[\(action.type.rawValue.uppercased())]` \(action.label) (\(action.screenContext))\n"
            }
            out += "\n"
        }

        let requests = RequestFolder.fold(crash.logWindow.apiLogEvents)
        if !requests.isEmpty {
            out += "## Pre-Crash Network Requests (\(requests.count))\n"
            for request in requests.prefix(maxRequests) {
                let status = request.outcome.statusCode.map(String.init) ?? "ERR"
                let duration = request.durationMs.map { "\($0)ms" } ?? ""
                out += "- [\(dateFormatter.string(from: request.startedAt))] "
                    + "`[\(request.method.uppercased())]` \(request.url) - Status: `\(status)` \(duration)\n"
            }
            out += "\n"
        }

        let logs = crash.logWindow.appLogEvents
        if !logs.isEmpty {
            out += "## Pre-Crash App Logs (\(logs.count))\n"
            for log in logs.prefix(maxLogs) {
                out += "- [\(dateFormatter.string(from: log.loggedAt))] "
                    + "`[\(log.level.rawValue.uppercased())]` `[\(log.tag)]` \(log.message)\n"
            }
            out += "\n"
        }

        return out
    }

    /// The one format every shared report uses — see `SharedReportFormat` and the 2026-09-17
    /// Decision. Kept as a name the call sites already use.
    static var defaultDateFormatter: DateFormatter { SharedReportFormat.timestamp }
}


import Foundation

/// One group in the inspector's grouped view — records nested under whatever they were grouped by.
///
/// Two axes produce these (ios-041): the User Action that caused the records (FR-039b, with the
/// **Unattributed** group of FR-039c for what no interaction explains — not a failure state, a
/// background poll genuinely has no originating action), and the base URL they went to.
struct ActionGroup: Equatable {

    /// What this group collects. `ActionGrouper` produces the first two, `BaseURLGrouper` the
    /// third (ios-041) — one type either way, because the table, the header card and the
    /// expand/collapse state must not learn which axis is on screen.
    enum Key: Equatable {
        case action(UserAction)
        /// Records the SDK could not tie to an interaction (FR-039c).
        case unattributed
        /// The base URL a request went to (scheme, host and port, ios-170), or the raw URL when it
        /// has no scheme (ios-041).
        case baseURL(String)
    }

    let key: Key
    let requests: [TrafficRequest]
    let logs: [AppLogEvent]

    init(key: Key, requests: [TrafficRequest], logs: [AppLogEvent]) {
        self.key = key
        self.requests = requests
        self.logs = logs
    }

    /// `nil` for Unattributed and for a base-URL group — neither is an interaction.
    var action: UserAction? {
        if case .action(let action) = key { return action }
        return nil
    }

    var isUnattributed: Bool { key == .unattributed }

    /// What the group header shows (FR-039b: label, timestamp, record count, success/error).
    var label: String {
        switch key {
        case .action(let action): return action.label
        case .unattributed:       return "Unattributed"
        case .baseURL(let host):  return host
        }
    }

    /// `nil` for Unattributed — it aggregates records from across the whole run and has no single
    /// moment. Showing the earliest record's time instead would read as an interaction timestamp.
    /// `nil` for a base-URL group for the same reason: a host is not something that happened.
    var occurredAt: Date? { action?.occurredAt }

    /// Identity for the inspector's expand/collapse state (ios-038). Keyed by the group's subject
    /// rather than by section index, so the 2-second refresh — which re-sorts and re-numbers
    /// sections as new records arrive — cannot silently collapse a different group than the
    /// tester chose. The unattributed literal matches Android's `UNATTRIBUTED_GROUP_KEY`.
    var collapseKey: String {
        switch key {
        case .action(let action): return action.actionId.uuidString
        case .unattributed:       return "__unattributed__"
        case .baseURL(let host):  return "host:\(host)"
        }
    }

    var recordCount: Int { requests.count + logs.count }

    /// The count of what a given tab actually displays.
    ///
    /// The header must not say "5 records" over two visible rows because the other three are
    /// logs on the tab next door — the 2026-08-07 rule that every number the SDK shows is in the
    /// same units as what is on screen.
    func recordCount(onLogsTab: Bool) -> Int {
        onLogsTab ? logs.count : requests.count
    }

    func isEmpty(onLogsTab: Bool) -> Bool { recordCount(onLogsTab: onLogsTab) == 0 }

    /// Requests only: a log line has no success/failure of its own. Error *level* logs are
    /// surfaced separately by `errorLogCount`.
    var successCount: Int { requests.filter { $0.outcome.isSuccess }.count }
    var errorCount: Int { requests.filter { $0.outcome.isError }.count }
    var errorLogCount: Int { logs.filter { $0.level == .error }.count }

    /// FR-039d: an action that produced no records still appears, as an empty group. A tap that
    /// fired nothing is a finding — often *the* finding — not noise to hide.
    var isEmpty: Bool { recordCount == 0 }
}

/// Builds the grouped view.
enum ActionGrouper {

    /// - Parameters:
    ///   - actions: every retained user action, oldest first or not — order here is irrelevant.
    ///   - requests: already folded and **already filtered** by the caller's query.
    ///   - logs: already filtered.
    ///   - sortOrder: applied to the groups, by action time.
    ///   - hidingEmptyGroups: `true` when a search or filter is active (FR-039e), `false`
    ///     otherwise (FR-039d). The two requirements only look contradictory: an action with no
    ///     records is always shown, *unless* the tester narrowed the list, in which case a group
    ///     with nothing matching is noise.
    ///   - onLogsTab: which kind of record is on screen. Emptiness is judged against **what this
    ///     tab shows**, so an action that produced logs but no traffic is correctly an empty
    ///     group on the traffic tab — which is what FR-039d is describing there.
    static func group(
        actions: [UserAction],
        requests: [TrafficRequest],
        logs: [AppLogEvent],
        sortOrder: InspectorSortOrder,
        hidingEmptyGroups: Bool,
        onLogsTab: Bool = false
    ) -> [ActionGroup] {

        var requestsByAction: [UUID: [TrafficRequest]] = [:]
        var unattributedRequests: [TrafficRequest] = []
        var logsByAction: [UUID: [AppLogEvent]] = [:]
        var unattributedLogs: [AppLogEvent] = []

        // The set of actions still retained. A record whose action has been **evicted from the
        // ring buffer** must not vanish with it: the three live buffers are bounded
        // independently, so a long run can drop an action while its traffic is still held. Those
        // records go to Unattributed, which is exactly what FR-039c's "never dropped" means here.
        let known = Set(actions.map(\.actionId))

        for request in requests {
            if let id = request.actionId, known.contains(id) {
                requestsByAction[id, default: []].append(request)
            } else {
                unattributedRequests.append(request)
            }
        }
        for log in logs {
            if let id = log.actionId, known.contains(id) {
                logsByAction[id, default: []].append(log)
            } else {
                unattributedLogs.append(log)
            }
        }

        var groups = actions.map { action in
            ActionGroup(
                key: .action(action),
                requests: requestsByAction[action.actionId] ?? [],
                logs: logsByAction[action.actionId] ?? []
            )
        }

        if hidingEmptyGroups {
            groups = groups.filter { !$0.isEmpty(onLogsTab: onLogsTab) }
        }

        groups.sort { left, right in
            guard let a = left.occurredAt, let b = right.occurredAt else { return false }
            return sortOrder == .newestFirst ? a > b : a < b
        }

        // Unattributed goes last whichever way the list is sorted. It is not an interaction, so
        // it has no place in an interaction timeline — and it aggregates records from across the
        // whole run, so any position would be a fiction. Always last means always findable.
        let unattributed = ActionGroup(
            key: .unattributed, requests: unattributedRequests, logs: unattributedLogs
        )
        // Unlike an action group, an empty Unattributed group says nothing: there is no
        // interaction it would be reporting on. Judged per tab, for the same reason as above.
        if !unattributed.isEmpty(onLogsTab: onLogsTab) {
            groups.append(unattributed)
        }

        return groups
    }
}

/// Groups traffic by the server it went to (ios-041), keyed and ordered as Android's
/// `buildApiBaseUrlGroups` (ios-170).
///
/// The second axis the tester can pick, and it answers a question the action axis cannot: *what
/// is this app talking to.* A host app's traffic is its own API plus an auth service plus a CDN
/// plus whatever every embedded third-party SDK calls, and until ios-040 the list did not even
/// name the host — let alone let a tester see one server's traffic on its own.
///
/// Deliberately **not** offered for app logs: a log line has no URL, and a "group by base URL"
/// that silently put every log in one bucket would be an axis that exists on screen and means
/// nothing. `InspectorView` offers the chip on the Network tab only.
enum BaseURLGrouper {

    /// - Parameter requests: already folded, **already filtered** and already sorted by the
    ///   caller's query, which orders the rows inside each group.
    ///
    /// The groups themselves are ordered by their most recent record, newest first, whatever the
    /// sort, as Android's are (ios-170): a tester scanning for what just happened wants the server
    /// that just answered at the top.
    static func group(requests: [TrafficRequest]) -> [ActionGroup] {

        // Insertion-ordered accumulation, then one sort — a dictionary alone would make the
        // group order depend on hashing, which changes between runs.
        var order: [String] = []
        var byHost: [String: [TrafficRequest]] = [:]

        for request in requests {
            let host = Self.baseURL(of: request)
            if byHost[host] == nil { order.append(host) }
            byHost[host, default: []].append(request)
        }

        // There is no empty group here and no Unattributed one. A host exists in this list only
        // because a request went to it, so FR-039d's "an action that fired nothing still appears"
        // has no counterpart — and every request has a URL, so nothing is unattributable.
        let groups = order.map { host in
            ActionGroup(key: .baseURL(host), requests: byHost[host] ?? [], logs: [])
        }

        return groups.sorted { left, right in
            let a = left.requests.map(\.startedAt).max() ?? .distantPast
            let b = right.requests.map(\.startedAt).max() ?? .distantPast
            guard a != b else { return left.label < right.label }
            return a > b
        }
    }

    /// The base URL: scheme, host and port, as sent (`https://api.example.com`,
    /// `http://localhost:8080`), or the whole URL when it has no scheme.
    ///
    /// Android's `baseUrlOf`, character for character (ios-170), so one run groups the same on
    /// both platforms. Read off the string rather than through `URLComponents`, which below iOS 17
    /// refuses a URL with raw characters such as `|` or `{` and so made each such request a group
    /// of its own, titled with its whole URL. The port is part of the key: two services on one
    /// host are two groups.
    ///
    /// A URL with no scheme keeps its own text rather than being swept into an "Unknown" bucket:
    /// the string is what the host app actually asked for, and seeing it is how a tester
    /// recognises the bug. A bucket would hide several different broken URLs behind one label.
    static func baseURL(of request: TrafficRequest) -> String {
        let url = request.url
        guard let scheme = url.range(of: "://") else { return url }
        let end = url[scheme.upperBound...].firstIndex(of: "/") ?? url.endIndex
        return String(url[..<end])
    }
}

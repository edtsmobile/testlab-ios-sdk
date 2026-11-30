import Foundation

/// What the inspector shows for one **request**, folded from the several `APILogEvent`s that
/// describe it (FR-027b).
///
/// ## Why folding exists
///
/// `APILogEvent` is a *phase* record: one request emits `started`, usually `body_captured`, then
/// `response_received` and `completed` — all sharing a `requestId` (FR-036). That shape is right
/// for the wire, because FR-025 needs the desktop to show a request **before** its response
/// arrives. It is wrong for a list: rendering it directly gives four rows per request, three of
/// them duplicates, and a "total" that counts phases instead of calls.
///
/// So the inspector folds. The fold is also what produces the in-progress state honestly — a
/// request with a `started` and no terminal phase is still running, not missing.
/// Where the inspector reads records from.
///
/// Two implementations and no third: the live ring buffers, and an archived session's `LogWindow`
/// being replayed read-only (FR-027d). The seam exists so replay is the *same* list code over
/// different records — a second rendering path would drift from the live one, and the tester would
/// be comparing a past run against a screen that behaves differently.
protocol InspectorRecordSource {
    var apiLogEvents: [APILogEvent] { get }
    var appLogEvents: [AppLogEvent] { get }
    var userActions: [UserAction] { get }

    /// Whether this tab's oldest records have been evicted, and the cap that evicted them
    /// (ios-042). `nil` when nothing has been dropped.
    func evictionNotice(for tab: QACaptureTab) -> Int?
}

extension InspectorRecordSource {

    /// The `UserAction` a record is attributed to, looked up **in the source the record came
    /// from** (ios-049).
    ///
    /// Which source matters, and is why this hangs off the protocol rather than reaching for the
    /// live store. A crash report's records come from `crash.logWindow`, a copy taken at crash
    /// time; resolving one of those against the live buffers would name whatever action happens
    /// to hold that id *now*, or nothing, on a screen whose whole promise is that it shows the
    /// device as it was. Same rule the fold already follows.
    func action(for actionId: UUID?) -> UserAction? {
        guard let actionId = actionId else { return nil }
        return userActions.first { $0.actionId == actionId }
    }
}

extension EphemeralLogStore: InspectorRecordSource {
    func evictionNotice(for tab: QACaptureTab) -> Int? {
        hasOverflowed(tab) ? capacity(of: tab) : nil
    }
}

extension LogWindow: InspectorRecordSource {
    /// An archive cannot answer this. It is a **copy** taken from the live buffers (the
    /// 2026-08-10 Decision) and carries no record of what those buffers had already dropped
    /// before the snapshot — so it says nothing rather than claiming nothing was lost.
    ///
    /// The replay screen states the general form of this already: past sessions hold what the
    /// buffers held at snapshot time, never a complete log. Adding a per-tab flag to `LogWindow`
    /// would be a wire change to a type that crosses to the desktop inside `crash_report`.
    func evictionNotice(for tab: QACaptureTab) -> Int? { nil }
}

struct TrafficRequest: Equatable {

    /// How a request ended, as far as the tester needs to see it.
    enum Outcome: Equatable {
        /// Started, no terminal phase yet. Not an error — FR-025's in-progress state.
        case inProgress
        case success(statusCode: Int)
        /// A transport/decoding failure, or a status the host would treat as a failure.
        case failure(statusCode: Int?, error: String?)

        var isError: Bool {
            if case .failure = self { return true }
            return false
        }

        var isSuccess: Bool {
            if case .success = self { return true }
            return false
        }

        var statusCode: Int? {
            switch self {
            case .inProgress: return nil
            case .success(let code): return code
            case .failure(let code, _): return code
            }
        }
    }

    let requestId: UUID
    let actionId: UUID?
    let method: String
    let url: String
    let startedAt: Date
    let outcome: Outcome
    let durationMs: Int?
    let responseSizeBytes: Int?

    /// The detail view's sections (FR-027c) and the cURL export.
    ///
    /// Carried on the fold rather than re-read from the buffer at open time: the row the tester
    /// tapped is a snapshot, and re-reading could return a *different* set of phases — the
    /// request may have completed, or the ring buffer may have evicted it — so the detail would
    /// disagree with the row that opened it.
    ///
    /// All of these retain the host's values verbatim (TC-003). Nothing here masks or filters.
    let requestHeaders: [String: String]
    let requestBodyPreview: String?
    let responseHeaders: [String: String]?
    let responseBodyPreview: String?
    let error: String?

    /// `4xx` and `5xx` are failures to a tester even though the transport succeeded. This is the
    /// line the summary strip's "Errors" chip counts on, and the status filter selects by.
    static let errorStatusFloor = 400

    /// What a list row shows: **host + path**, with the query kept and the scheme dropped
    /// (ios-040).
    ///
    /// The path alone was the design mock's shape — its fixture carries `url` and `host` as two
    /// fields and the row prints only the first — and it is wrong the moment a host app talks to
    /// more than one service. `/status/200` on the row cannot be told from the same path on a
    /// second API, a staging host, or a third-party SDK's server, and "which server answered
    /// that" is a question a QA tester asks constantly.
    ///
    /// The scheme is dropped because `https://` is on essentially every row and buys no
    /// information for the width it costs; the query is kept because the design shows it
    /// (`/api/v2/search?q=shoes`) and it is often the part being tested. Falls back to the whole
    /// string rather than to an empty label — a row reading only `GET` tells the tester nothing.
    var displayURL: String {
        guard let components = URLComponents(string: url) else { return url }
        let host = components.host ?? ""
        let path = components.path
        guard !host.isEmpty || !path.isEmpty else { return url }
        let base = host + path
        if let query = components.query, !query.isEmpty {
            return "\(base)?\(query)"
        }
        return base
    }

    /// The path and query alone, for a row whose group header already names the base URL
    /// (ios-041).
    ///
    /// Under an `https://api.shopcore.io` header, every row repeating it is noise — and ios-040's
    /// reason for showing the host does not apply where the host is not in question.
    ///
    /// Android's `apiPathAndQueryOf`, character for character (ios-170): everything from the first
    /// `/` after the authority, as sent. Not `URLComponents`, which below iOS 17 refuses a URL with
    /// raw characters such as `|` or `{` and left the row showing the whole URL, and which decodes
    /// the path the tester is trying to read.
    var displayPath: String {
        guard !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "/" }
        let hostStart = url.range(of: "://")?.upperBound ?? url.startIndex
        let afterAuthority = url[hostStart...]
        if let slash = afterAuthority.firstIndex(of: "/") {
            return String(url[slash...])
        }
        if let question = afterAuthority.firstIndex(of: "?") {
            return "/" + url[question...]
        }
        return "/"
    }

    /// The grouping key for the endpoint filter — the **path alone**, with host and query dropped
    /// (ios-040).
    ///
    /// Deliberately coarser than what the row displays. A tester filtering to "the checkout call"
    /// means the endpoint, not the host that served it, so the same path against staging and
    /// production is one chip rather than two — and a run that switches environments mid-session
    /// does not silently split its own history into two filters.
    ///
    /// Query dropped for the older reason: included, every page of a paginated endpoint would be
    /// its own chip, which is the opposite of what a filter is for.
    ///
    /// Note this is **coarser than Android's**, whose `apiEndpointOf`/`baseUrlOf` filter keys on
    /// the base URL (one chip per host). A filter's grouping is UI, not the observable output
    /// Principle II binds — but the two SDKs' testers do see different chips, so it is recorded
    /// in `FEATURES.md`'s open questions rather than left to be discovered.
    var endpoint: String {
        guard let components = URLComponents(string: url) else { return url }
        let path = components.path
        return path.isEmpty ? (components.host ?? url) : path
    }
}

/// Folds phase events into requests.
enum RequestFolder {

    /// - Returns: one entry per `requestId`, ordered by when the request **started**.
    ///
    /// Ordering by start rather than by arrival is deliberate: a slow request that started first
    /// must not jump below a fast one that started later and finished sooner, or the list stops
    /// reflecting the order the tester did things in.
    static func fold(_ events: [APILogEvent]) -> [TrafficRequest] {
        var order: [UUID] = []
        var grouped: [UUID: [APILogEvent]] = [:]

        for event in events {
            if grouped[event.requestId] == nil {
                order.append(event.requestId)
            }
            grouped[event.requestId, default: []].append(event)
        }

        return order.compactMap { id in
            grouped[id].flatMap(request(from:))
        }
        .sorted { $0.startedAt < $1.startedAt }
    }

    /// All phases of one request. `nil` only if handed an empty array.
    static func request(from phases: [APILogEvent]) -> TrafficRequest? {
        guard let first = phases.min(by: { $0.startedAt < $1.startedAt }) else { return nil }

        // Later phases carry the outcome; earlier ones carry the request. Reading each field from
        // wherever it is last known avoids depending on a particular phase having arrived.
        let statusCode = phases.compactMap(\.statusCode).last
        let error = phases.compactMap(\.error).last
        let duration = phases.compactMap(\.durationMs).last
        let size = phases.compactMap(\.responseSizeBytes).last
        let hasTerminalPhase = phases.contains {
            $0.phase == .completed || $0.phase == .failed || $0.phase == .responseReceived
        }

        let outcome: TrafficRequest.Outcome
        if let error = error, !error.isEmpty {
            outcome = .failure(statusCode: statusCode, error: error)
        } else if let statusCode = statusCode {
            outcome = statusCode >= TrafficRequest.errorStatusFloor
                ? .failure(statusCode: statusCode, error: nil)
                : .success(statusCode: statusCode)
        } else if hasTerminalPhase {
            // Terminated with neither a status nor an error. Rare, but reporting it as still
            // in-progress would leave a row spinning forever.
            outcome = .failure(statusCode: nil, error: nil)
        } else {
            outcome = .inProgress
        }

        // Each field from wherever it is last known, for the same reason as the outcome fields:
        // request headers arrive on `started`, the request body on `body_captured`, and the
        // response halves on `response_received`/`completed`. A phase that never arrived leaves
        // its field empty rather than shifting another phase's value into it.
        let requestHeaders = phases
            .first { !$0.requestHeaders.isEmpty }?.requestHeaders ?? [:]
        let requestBody = phases.compactMap(\.requestBodyPreview).last
        let responseHeaders = phases.compactMap(\.responseHeaders).last
        let responseBody = phases.compactMap(\.responseBodyPreview).last

        return TrafficRequest(
            requestId: first.requestId,
            actionId: first.actionId,
            method: first.method,
            url: first.url,
            startedAt: first.startedAt,
            outcome: outcome,
            durationMs: duration,
            responseSizeBytes: size,
            requestHeaders: requestHeaders,
            requestBodyPreview: requestBody,
            responseHeaders: responseHeaders,
            responseBodyPreview: responseBody,
            error: error
        )
    }
}

/// The running total/success/error summary (FR-027b).
struct TrafficSummary: Equatable {

    let total: Int
    let success: Int
    let errors: Int

    /// Counts **requests**, not phase events — see `TrafficRequest`. In-progress requests count
    /// toward the total and toward neither of the other two, which is what makes
    /// `success + errors <= total` rather than an identity.
    init(requests: [TrafficRequest]) {
        total = requests.count
        success = requests.filter { $0.outcome.isSuccess }.count
        errors = requests.filter { $0.outcome.isError }.count
    }
}

// MARK: - Query

/// Newest or oldest first (FR-027b's sort-order control).
enum InspectorSortOrder: String, CaseIterable {
    case newestFirst
    case oldestFirst
}

/// The traffic tab's status filter.
enum TrafficStatusFilter: String, CaseIterable {
    case all
    case success
    case errors
}

/// Everything the traffic list is filtered and ordered by.
///
/// A value type with pure methods, so every rule below is testable without a screen. The view
/// owns one of these and re-derives its rows whenever it changes.
struct TrafficQuery: Equatable {

    var searchText: String = ""
    var sortOrder: InspectorSortOrder = .newestFirst
    var status: TrafficStatusFilter = .all
    /// `nil` = every endpoint. Matches `TrafficRequest.endpoint`.
    var endpoint: String?

    /// Whether anything is narrowing the list — drives the toolbar's active-filter styling, and
    /// tells an empty list whether to say "nothing captured" or "nothing matches".
    var isNarrowing: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
            || status != .all
            || endpoint != nil
    }

    func apply(to requests: [TrafficRequest]) -> [TrafficRequest] {
        var result = requests

        if let endpoint = endpoint {
            result = result.filter { $0.endpoint == endpoint }
        }

        switch status {
        case .all:     break
        case .success: result = result.filter { $0.outcome.isSuccess }
        case .errors:  result = result.filter { $0.outcome.isError }
        }

        let needle = searchText.trimmingCharacters(in: .whitespaces)
        if !needle.isEmpty {
            result = result.filter { request in
                InspectorSearch.matches(needle, in: [
                    request.method,
                    request.url,
                    request.outcome.statusCode.map(String.init) ?? ""
                ])
            }
        }

        return sortOrder == .newestFirst
            ? result.sorted { $0.startedAt > $1.startedAt }
            : result.sorted { $0.startedAt < $1.startedAt }
    }

    /// The endpoints available to filter by, from what has actually been captured.
    ///
    /// Derived rather than configured: a fixed list would either miss the host's real endpoints
    /// or offer chips that match nothing.
    static func endpoints(in requests: [TrafficRequest]) -> [String] {
        Array(Set(requests.map(\.endpoint))).sorted()
    }
}

/// Everything the app-log list is filtered and ordered by (FR-037a: searchable/filterable by
/// level and tag).
struct LogQuery: Equatable {

    var searchText: String = ""
    var sortOrder: InspectorSortOrder = .newestFirst
    /// `nil` = every level.
    var level: AppLogEvent.Level?
    /// `nil` = every tag.
    var tag: String?

    var isNarrowing: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
            || level != nil
            || tag != nil
    }

    func apply(to events: [AppLogEvent]) -> [AppLogEvent] {
        var result = events

        if let tag = tag {
            result = result.filter { $0.tag == tag }
        }
        if let level = level {
            result = result.filter { $0.level == level }
        }

        let needle = searchText.trimmingCharacters(in: .whitespaces)
        if !needle.isEmpty {
            result = result.filter { event in
                InspectorSearch.matches(needle, in: [event.message, event.tag, event.level.rawValue])
            }
        }

        return sortOrder == .newestFirst
            ? result.sorted { $0.loggedAt > $1.loggedAt }
            : result.sorted { $0.loggedAt < $1.loggedAt }
    }

    static func tags(in events: [AppLogEvent]) -> [String] {
        Array(Set(events.map(\.tag))).sorted()
    }
}

enum InspectorSearch {

    /// Case- and diacritic-insensitive substring match across several fields.
    ///
    /// Diacritic-insensitive because the thing being searched is a host app's own log messages
    /// and URLs, which are whatever language that app is written in — and a tester typing `cafe`
    /// who is not shown `café` will conclude the log is missing, not that their search was
    /// literal.
    static func matches(_ needle: String, in haystacks: [String]) -> Bool {
        haystacks.contains { haystack in
            haystack.range(
                of: needle, options: [.caseInsensitive, .diacriticInsensitive]
            ) != nil
        }
    }
}

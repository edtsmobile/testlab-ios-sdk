import Foundation

/// "Search within a body with match navigation" (FR-027c).
///
/// A value type holding the matches and which one is current, so the ▲/▼ stepping rule is
/// testable without a text view. The view's only job is to highlight `matches` and scroll to
/// `currentMatch`.
struct DetailTextSearch: Equatable {

    private(set) var matches: [Range<String.Index>] = []
    private(set) var currentIndex: Int = 0
    private(set) var query: String = ""

    /// The text being searched. Held so navigation can re-derive positions without the caller
    /// passing it back in.
    private var text: String = ""

    init() {}

    init(text: String, query: String) {
        self.text = text
        update(query: query)
    }

    var matchCount: Int { matches.count }
    var hasMatches: Bool { !matches.isEmpty }

    /// The current match, or `nil` when the query matches nothing.
    var currentMatch: Range<String.Index>? {
        guard matches.indices.contains(currentIndex) else { return nil }
        return matches[currentIndex]
    }

    /// `"3/17"` — the design's `.detail-search-count` — or `nil` when there is nothing to count.
    /// Shown next to the stepper so the tester knows whether ▼ will wrap or whether they have
    /// seen everything.
    var positionLabel: String? {
        guard hasMatches else { return nil }
        return "\(currentIndex + 1)/\(matches.count)"
    }

    mutating func update(text: String) {
        self.text = text
        update(query: query)
    }

    mutating func update(query: String) {
        self.query = query
        let needle = query.trimmingCharacters(in: .whitespaces)

        guard !needle.isEmpty, !text.isEmpty else {
            matches = []
            currentIndex = 0
            return
        }

        var found: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(
                of: needle,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: searchStart..<text.endIndex
              ) {
            found.append(range)
            // Advance by one character, not past the whole match: overlapping occurrences are
            // still separate matches to a reader stepping through them, and `aa` in `aaa` is two
            // places worth stopping at.
            searchStart = text.index(after: range.lowerBound)
        }

        matches = found
        currentIndex = 0
    }

    /// ▼. Wraps to the first match at the end.
    ///
    /// Wrapping rather than stopping: a stepper that goes dead at the last match leaves the
    /// tester unsure whether it broke or whether they are at the end, and the position label
    /// already tells them which.
    mutating func advance() {
        guard hasMatches else { return }
        currentIndex = (currentIndex + 1) % matches.count
    }

    /// ▲. Wraps to the last match at the start.
    mutating func retreat() {
        guard hasMatches else { return }
        currentIndex = (currentIndex - 1 + matches.count) % matches.count
    }
}

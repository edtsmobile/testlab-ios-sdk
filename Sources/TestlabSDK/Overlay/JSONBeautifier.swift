import Foundation

/// Re-indents a JSON body for the record detail (ios-048).
///
/// **Not built on `JSONSerialization`,** which is the obvious choice and the wrong one, for two
/// independent reasons:
///
/// 1. **It loses key order.** `jsonObject(with:)` returns an `NSDictionary`, which has none.
///    Round-tripping `{"zeta":1,"alpha":2,"mu":3,"beta":4,"omega":5,"delta":6}` through it and
///    back out `.prettyPrinted` yields `omega, delta, alpha, zeta, mu, beta` — measured, not
///    assumed. For a tool whose entire job is showing what the server sent, silently reordering
///    the response is a defect, and a quiet one: the body still looks plausible.
/// 2. **It cannot format a truncated body,** and this SDK's bodies are truncated by design.
///    `TrafficInterceptor` keeps 8 KB and appends `…`, so any larger JSON response is invalid
///    JSON by the time it reaches this screen — exactly the responses a tester most wants
///    reformatted.
///
/// So this walks the characters and re-indents structurally, which answers both: order is
/// whatever order the bytes were in, and a body that stops mid-object simply stops. Android
/// reaches the same code by a different route — `formatJsonPretty` tries Gson first and falls
/// back to a scanner for exactly case 2; Gson preserves order (`LinkedTreeMap`) so it never hits
/// case 1.
///
/// Whitespace-only: no token is added, removed, or re-encoded, so the text on screen still says
/// precisely what arrived. `CurlCommand` is unaffected — it reads the model, not this, so an
/// exported command still carries the body as the app sent it.
enum JSONBeautifier {

    /// One indent level. Two spaces, matching Android's scanner.
    private static let indentUnit = "  "

    /// Whether a body should be treated as JSON at all.
    ///
    /// The opening brace, not a `Content-Type` check: the header is often absent on a preview,
    /// frequently wrong (`text/plain` for a JSON error page is common), and a body that starts
    /// with `{` is one a tester wants indented whatever the server claimed it was.
    static func looksLikeJSON(_ text: String?) -> Bool {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              let first = trimmed.first else { return false }
        return first == "{" || first == "["
    }

    /// The body as it should appear on screen — re-indented when it looks like JSON, returned
    /// untouched when it does not.
    static func pretty(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard looksLikeJSON(trimmed) else { return raw }

        var out = ""
        // Indentation roughly a third again on a typical nested body; one allocation beats many.
        out.reserveCapacity(trimmed.count + trimmed.count / 3)

        var depth = 0
        var inString = false
        var escaped = false
        var index = trimmed.startIndex

        while index < trimmed.endIndex {
            let character = trimmed[index]

            if inString {
                // Inside a string every byte is content — including whitespace, braces and
                // commas, which is the whole reason this is a scanner and not a splitter.
                out.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                index = trimmed.index(after: index)
                continue
            }

            switch character {
            case "\"":
                inString = true
                out.append(character)

            case "{", "[":
                // An empty container stays on one line. Opened and closed across three lines it
                // reads as a container whose contents failed to render, which is the one thing a
                // tester must not have to wonder about on this screen.
                if let closing = nextSignificantIndex(after: index, in: trimmed),
                   trimmed[closing] == (character == "{" ? "}" : "]") {
                    out.append(character)
                    out.append(trimmed[closing])
                    index = trimmed.index(after: closing)
                    continue
                }
                // A second top-level value means newline-delimited JSON — a log or streaming
                // endpoint answering with one object per line, which httpbin's `/stream/<n>`
                // produces and real APIs do too. Without this the objects run together as `}{`
                // on one line, which reads as a rendering fault rather than as a stream.
                if depth == 0, !out.isEmpty { out.append("\n") }
                depth += 1
                out.append(character)
                out.append("\n")
                out.append(indentation(depth))

            case "}", "]":
                // `max(0,…)` because a truncated body can close a container this scanner never
                // saw opened; going negative would then indent the rest of the file backwards.
                depth = max(0, depth - 1)
                out.append("\n")
                out.append(indentation(depth))
                out.append(character)

            case ",":
                out.append(character)
                out.append("\n")
                out.append(indentation(depth))

            case ":":
                out.append(": ")

            default:
                // Whitespace between tokens is the server's formatting, and this is replacing it.
                // Anything else — a number, `true`, `null`, or the `…` a truncated preview ends
                // with — is content and is kept.
                if !character.isWhitespace { out.append(character) }
            }

            index = trimmed.index(after: index)
        }

        return out
    }

    private static func indentation(_ depth: Int) -> String {
        String(repeating: indentUnit, count: max(0, depth))
    }

    /// The next non-whitespace character's index, for the empty-container lookahead.
    private static func nextSignificantIndex(
        after index: String.Index, in text: String
    ) -> String.Index? {
        var cursor = text.index(after: index)
        while cursor < text.endIndex {
            if !text[cursor].isWhitespace { return cursor }
            cursor = text.index(after: cursor)
        }
        return nil
    }
}

import Foundation

/// Builds the "equivalent cURL command" FR-027c asks for, from a captured request.
///
/// Protocol v2 keeps captured values verbatim, so the command reproduces headers and body content
/// exactly as observed. A length-limited body remains explicitly identified as a preview.
///
/// ## Shell safety
///
/// Every interpolated value is single-quoted with embedded quotes escaped. A URL or header value
/// from a host app is arbitrary text, and a command that a tester pastes into a shell is one of
/// the few places in this SDK where getting quoting wrong does something worse than look untidy.
enum CurlCommand {

    /// Headers cURL sets itself, and which would be wrong to replay verbatim.
    ///
    /// `Content-Length` is recomputed from `--data`, and a stale one makes the server hang or
    /// reject the body. `Host` follows the URL. Both are on almost every captured request.
    static let derivedHeaders: Set<String> = ["content-length", "host"]

    /// - Parameter request: a folded request containing the captured values verbatim.
    /// - Parameter body: the whole request body when it was kept (ios-147); the preview otherwise.
    static func build(for request: TrafficRequest, body fullBody: String? = nil) -> String {
        var lines: [String] = []

        // `--request` before the URL, and the URL quoted: a query string with `&` in it would
        // otherwise background the command at the first ampersand.
        lines.append("curl --request \(shellQuoted(request.method.uppercased()))")
        lines.append("  --url \(shellQuoted(request.url))")

        // Sorted so the same request always exports the same command — the conformance suite
        // (ios-018) compares against Android, and dictionary order is not stable.
        for key in request.requestHeaders.keys.sorted() {
            guard !derivedHeaders.contains(key.lowercased()) else { continue }
            let value = request.requestHeaders[key] ?? ""
            lines.append("  --header \(shellQuoted("\(key): \(value)"))")
        }

        if let body = fullBody ?? request.requestBodyPreview, !body.isEmpty {
            // `--data-raw`, not `--data`: `--data` strips newlines and, for a body beginning with
            // `@`, reads a file off the tester's disk instead of sending the text.
            lines.append("  --data-raw \(shellQuoted(body))")
        }

        return lines.joined(separator: " \\\n")
    }

    /// Whether the body shown is a truncated preview, so the exported command is known to be
    /// incomplete (`TrafficInterceptor.bodyPreviewLimitBytes`, 8 KB).
    ///
    /// A silently truncated body would produce a command that looks complete and sends a
    /// different payload — worse than one that admits it is a preview.
    /// With the whole body kept (ios-147) only one past the 1 MB full-body limit is incomplete.
    static func bodyIsTruncated(in request: TrafficRequest, fullBody: String? = nil) -> Bool {
        if let fullBody = fullBody {
            return fullBody.utf8.count >= TrafficInterceptor.fullBodyLimitBytes
        }
        guard let body = request.requestBodyPreview else { return false }
        return body.utf8.count >= TrafficInterceptor.bodyPreviewLimitBytes
    }

    /// POSIX single-quoting: wrap in `'…'` and replace each `'` with `'\''`.
    ///
    /// Single quotes because inside them the shell interprets nothing at all — no `$`, no
    /// backtick, no backslash. Double-quoting (which the design mock uses) would let a captured
    /// URL containing `$(…)` execute when pasted.
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

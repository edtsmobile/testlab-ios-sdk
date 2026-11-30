import Foundation

/// JSON syntax tokens for the body sections (ios-050).
///
/// ios-048 taught the bodies to indent; this is the other half — Android's `tokenizeJson`, which
/// has had it since its detail view was written. The scanner is deliberately the same shape as
/// Android's, token class for token class, so the same payload reads the same on both SDKs.
///
/// **A scanner, not a parser.** A captured body is a *preview* and may be truncated mid-value
/// (`TrafficInterceptor.bodyPreviewLimitBytes`, 8 KB), so anything that has to see a whole
/// well-formed document would colour nothing exactly when the body is most interesting. This walks
/// the text and colours what it recognises, leaving the rest alone.
///
/// UIKit-free: the rules are the feature, and they are pinned on the fast macOS suite.
enum JSONSyntax {

    enum Kind: Equatable {
        /// A quoted string in key position — the next non-space character is `:`.
        case key
        case string
        case number
        /// `true`, `false`, `null`.
        case literal
    }

    struct Token: Equatable {
        let range: Range<String.Index>
        let kind: Kind
    }

    static func tokens(in text: String) -> [Token] {
        var tokens: [Token] = []
        var i = text.startIndex

        while i < text.endIndex {
            let c = text[i]
            if c == "\"" {
                let start = i
                i = text.index(after: i)
                // `\\` consumes the escape *and* what it escapes, so `"a\""` is one token rather
                // than a string that ends early and a stray quote that starts another.
                while i < text.endIndex {
                    if text[i] == "\\" {
                        i = text.index(i, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                    } else if text[i] == "\"" {
                        i = text.index(after: i)
                        break
                    } else {
                        i = text.index(after: i)
                    }
                }
                var j = i
                while j < text.endIndex, text[j].isWhitespace { j = text.index(after: j) }
                let isKey = j < text.endIndex && text[j] == ":"
                tokens.append(Token(range: start..<i, kind: isKey ? .key : .string))
            } else if c.isNumber || (c == "-" && isDigit(text, after: i)) {
                let start = i
                i = text.index(after: i)
                while i < text.endIndex, text[i].isNumber || ".eE+-".contains(text[i]) {
                    i = text.index(after: i)
                }
                // Checked rather than assumed: `1.2.3` and `5e` are matched by the greedy walk
                // above and are not numbers, and colouring them would state something false about
                // the payload.
                if isJSONNumber(String(text[start..<i])) {
                    tokens.append(Token(range: start..<i, kind: .number))
                }
            } else if let literal = literal(at: i, in: text) {
                tokens.append(Token(range: i..<literal, kind: .literal))
                i = literal
            } else {
                i = text.index(after: i)
            }
        }
        return tokens
    }

    private static func isDigit(_ text: String, after index: String.Index) -> Bool {
        let next = text.index(after: index)
        return next < text.endIndex && text[next].isNumber
    }

    /// A literal only when it stands alone — `nullable` is a word that starts with `null`, and
    /// colouring its first four characters would be worse than colouring none of it.
    private static func literal(at index: String.Index, in text: String) -> String.Index? {
        for word in ["true", "false", "null"] {
            guard text[index...].hasPrefix(word) else { continue }
            let end = text.index(index, offsetBy: word.count)
            let beforeOK = index == text.startIndex || !isWordCharacter(text[text.index(before: index)])
            let afterOK = end == text.endIndex || !isWordCharacter(text[end])
            if beforeOK && afterOK { return end }
        }
        return nil
    }

    private static func isWordCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_"
    }

    /// JSON's own grammar for a number: an optional `-`, an integer part with no leading zeroes,
    /// an optional fraction, an optional exponent.
    static func isJSONNumber(_ candidate: String) -> Bool {
        var scanner = candidate[...]
        if scanner.first == "-" { scanner = scanner.dropFirst() }
        guard let first = scanner.first, first.isNumber else { return false }
        if first == "0" {
            scanner = scanner.dropFirst()
        } else {
            while let c = scanner.first, c.isNumber { scanner = scanner.dropFirst() }
        }
        if scanner.first == "." {
            scanner = scanner.dropFirst()
            guard let d = scanner.first, d.isNumber else { return false }
            while let c = scanner.first, c.isNumber { scanner = scanner.dropFirst() }
        }
        if let e = scanner.first, e == "e" || e == "E" {
            scanner = scanner.dropFirst()
            if let sign = scanner.first, sign == "+" || sign == "-" { scanner = scanner.dropFirst() }
            guard let d = scanner.first, d.isNumber else { return false }
            while let c = scanner.first, c.isNumber { scanner = scanner.dropFirst() }
        }
        return scanner.isEmpty
    }
}

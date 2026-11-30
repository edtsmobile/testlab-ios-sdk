import Foundation

/// The image URLs a text response body points at (ios-171), found the way Android's
/// `extractImageUrls` finds them, so one response lists the same pictures on both platforms.
///
/// A catalogue, a feed or a product page answers with JSON full of image links, and the tester
/// opening it wants to see *which* pictures the screen was given, not read forty URLs. Android
/// shows them as a strip of thumbnails above the body; this is the half of that which needs no
/// screen, kept free of UIKit so the macOS test run covers it.
enum ResponseImageURLs {

    /// Android's pattern, unchanged: an `http(s)` URL whose path ends in an image extension, with
    /// an optional query. JSON quotes, braces, angle brackets, backslashes and whitespace end it.
    private static let pattern = try! NSRegularExpression(
        pattern: #"https?://[^\s"'{}<>\\]+\.(?:png|jpe?g|webp|gif|svg|bmp|ico)(?:\?[^\s"'{}<>\\]*)?"#,
        options: [.caseInsensitive]
    )

    /// Every image URL in `text`, first appearance first, each once.
    ///
    /// `\/` is unescaped first, as Android does: a JSON encoder may escape every slash, and
    /// `https:\/\/cdn.example.com\/a.png` is still a link to a picture.
    static func extract(from text: String?) -> [String] {
        guard let text = text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        let unescaped = text.replacingOccurrences(of: "\\/", with: "/")
        let whole = NSRange(unescaped.startIndex..., in: unescaped)
        var seen = Set<String>()
        var urls: [String] = []
        for match in pattern.matches(in: unescaped, range: whole) {
            guard let range = Range(match.range, in: unescaped) else { continue }
            let url = String(unescaped[range])
            if seen.insert(url).inserted { urls.append(url) }
        }
        return urls
    }

    /// What a card and the preview sheet call a picture: the last path segment without its query,
    /// as Android's `substringAfterLast('/').substringBefore('?')`, or `fallback` when that is
    /// blank.
    static func fileName(of url: String, fallback: String) -> String {
        let afterSlash = url.range(of: "/", options: .backwards).map { String(url[$0.upperBound...]) }
            ?? url
        let name = afterSlash.components(separatedBy: "?").first ?? ""
        return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : name
    }
}

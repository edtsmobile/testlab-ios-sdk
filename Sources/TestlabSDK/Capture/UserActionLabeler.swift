import CoreGraphics
import Foundation

/// Derives a User Action's label, in FR-039i's fixed order:
/// **accessibility label → visible text → view identifier → positional fallback.**
///
/// The order is a contract, not a heuristic: `label_source` is on the wire
/// (`device-desktop-ws.md`) so the desktop can show *why* a label is generic, and the conformance
/// suite asserts iOS and Android derive labels in the same order for the same gesture. Reordering
/// these cases is a parity break, not a refactor.
///
/// **The label is never empty** (FR-039i). Every earlier source can be absent or blank; the
/// positional fallback always produces something, which is why it is a `switch` that ends in a
/// value rather than an optional chain that can run out.
enum UserActionLabeler {

    /// Labels longer than this are truncated with an ellipsis.
    ///
    /// The overlay's grouped view (FR-039b) shows one line per action on a phone-width list. An
    /// untruncated label from a paragraph-length accessibility string pushes the timestamp and
    /// record count off the row, which is the information the tester actually scans by.
    /// Truncation is display-shaping, not redaction — nothing sensitive reaches here.
    static let maximumLabelLength = 60

    static func resolve(_ target: UserActionTarget) -> (label: String, source: UserAction.LabelSource) {
        if let accessibility = normalised(target.accessibilityLabel) {
            return (accessibility, .accessibility)
        }
        // Second guard on FR-039g. The adapter is not supposed to put secure content here at all;
        // if a future target-builder ever does, the label path still refuses to publish it.
        if !target.isSecureEntry, let text = normalised(target.visibleText) {
            return (text, .text)
        }
        if let identifier = normalised(target.identifier) {
            return (identifier, .identifier)
        }
        return (positionalLabel(for: target.point), .positional)
    }

    /// The fallback that makes "never empty" true. Rounded to whole points: sub-point precision
    /// is noise a human reading a group header cannot use.
    static func positionalLabel(for point: CGPoint) -> String {
        "(\(Int(point.x.rounded())), \(Int(point.y.rounded())))"
    }

    /// `nil` for anything that would render as blank — including a string that is only
    /// whitespace, which UIKit hands back more often than it looks like it would (an empty
    /// `UILabel`, a button with a space for a title). Treating those as usable is how an
    /// "impossible" empty label reaches the overlay.
    private static func normalised(_ raw: String?) -> String? {
        guard let raw = raw else { return nil }

        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }

        guard collapsed.count > maximumLabelLength else { return collapsed }
        return String(collapsed.prefix(maximumLabelLength - 1)) + "…"
    }
}

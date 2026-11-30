import Foundation

/// The line format every shared Markdown report in this SDK uses (ios-088).
///
/// Three artefacts render the same kinds of thing — a crash (ios-055), one HTTP transaction
/// (ios-085), a whole list (ios-086) — and each had started to answer "how is an instant written"
/// on its own. One home, so the answer can only be given once.
///
/// **ISO-8601 UTC with milliseconds**, matching Android's `formatIsoUtc`. Milliseconds are not
/// decoration here: a crash window is a couple of seconds wide, so at second resolution the
/// actions, requests and logs leading up to a crash collapse onto a handful of identical
/// timestamps and stop ordering anything. Fixed to UTC and POSIX rather than the device's locale,
/// because a crash timestamp in a ticket is read by whoever picks the ticket up.
enum SharedReportFormat {

    static let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter
    }()
}

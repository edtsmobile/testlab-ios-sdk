import Foundation

/// Remembers the last few lines seen on `stderr`, so the `OSLogStore` reader can tell an echo of a
/// line it already has from a line the host genuinely logged twice (ios-021).
///
/// Exists because the simulator, and a device with a debugger attached, mirror unified-log output
/// to `stderr` — where ios-005 captures it first. Bounded and time-boxed: this is a duplicate
/// filter, not a log.
final class PlatformLogEcho {

    static let shared = PlatformLogEcho()

    /// How long an echo can lag its original. Covers `OSLogHostCapture.minimumInterval` with room
    /// for a slow read, and no more — two identical lines a minute apart are two lines.
    static let window: TimeInterval = 30

    /// Bounded like every other buffer here. A tester generating more than this many `stderr`
    /// lines inside the window is generating more than the echo filter can help with anyway.
    static let capacity = 300

    private let lock = NSLock()
    private var entries: [(message: String, seenAt: Date)] = []

    private init() {}

    func record(_ message: String, now: Date = Date()) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        entries.append((trimmed, now))
        if entries.count > PlatformLogEcho.capacity {
            entries.removeFirst(entries.count - PlatformLogEcho.capacity)
        }
    }

    /// Whether `message` looks like something already captured from `stderr`.
    ///
    /// **Suffix, not equality.** The `stderr` copy carries the console's own prefix — a timestamp,
    /// the process name and the thread — ahead of the same text, so the composed message is the
    /// tail of it.
    func hasRecentlySeen(_ message: String, now: Date = Date()) -> Bool {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        entries.removeAll { now.timeIntervalSince($0.seenAt) > PlatformLogEcho.window }
        return entries.contains { $0.message.hasSuffix(trimmed) }
    }

    func resetForTesting() {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll()
    }
}

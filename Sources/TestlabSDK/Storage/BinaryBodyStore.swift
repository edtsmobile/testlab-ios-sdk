import Foundation

/// The bytes of a response body that has no text preview — kept so the tester can *see* an image
/// instead of reading `<8090 bytes, not UTF-8>` (ios-045).
///
/// **The pattern is `CaptureFileStore`'s, one layer over:** the record holds metadata, the bytes
/// live on disk, and nothing about the record changes. That is what makes this an iOS-local
/// change — `APILogEvent` crosses the wire inside `crash_report`, and carrying bytes on it would
/// have been a cross-project contract question.
///
/// **Not Android's mechanism, deliberately.** It sniffs the preview and hands the URL to Coil,
/// i.e. the SDK re-fetches. On iOS that second request would be claimed by this SDK's own
/// `TrafficInterceptor` and appear in the log as a request the host never made — a phantom in the
/// one record this SDK exists to keep honest — and it re-hits an endpoint that may be
/// authenticated, rate-limited or simply no longer returning what it returned.
///
/// **Live data, not durable.** These belong to events in the ring buffer (FR-035a), so clearing
/// the API log clears them and they are swept when their event is gone. They are deliberately
/// *not* in the durable set with crash reports and the capture library (FR-035c) — the
/// constitution keeps those classes apart, and a body is working data by the same argument its
/// event is.
final class BinaryBodyStore {

    /// A hard ceiling on what this can cost, as a backstop rather than the primary bound.
    ///
    /// The primary bound is structural: only an image body, or a text body longer than its
    /// preview, is kept; each is at most `TrafficInterceptor.fullBodyLimitBytes` (1 MB); and the
    /// oldest go first. It is **evidence a tester is looking at right now**, cheap next to the
    /// 500 MB the capture library may hold (FR-047).
    static let defaultLimitBytes = 64 * 1024 * 1024

    /// Which body of a request (ios-147). A response keeps the file name it always had.
    enum Part: String {
        case request
        case response
    }

    /// Since ios-147 this also holds **full text bodies** longer than the 8 KB preview, up to
    /// `TrafficInterceptor.fullBodyLimitBytes` (1 MB, Android's `peekBody` cap), so the detail can
    /// show, beautify and build cURL from the whole thing while the record, and the wire, keep
    /// the preview. On disk, not in the ring: a 2,000-record buffer of 1 MB bodies in memory would
    /// be gigabytes. 64 MB holds about sixty maximum-size bodies, and the oldest go first.

    private let directory: URL
    private let fileManager: FileManager
    private let limitBytes: Int
    private let lock = NSLock()
    /// Insertion order, for oldest-first eviction. Small by construction — see `defaultLimitBytes`.
    private var order: [String] = []
    /// What each body cost, so eviction subtracts what it added rather than asking the file
    /// system to tell it again — a file already gone would otherwise leak the count.
    private var sizes: [String: Int] = [:]
    private var bytesHeld = 0

    init(
        directory: URL,
        limitBytes: Int = BinaryBodyStore.defaultLimitBytes,
        fileManager: FileManager = .default
    ) {
        self.directory = directory
        self.limitBytes = limitBytes
        self.fileManager = fileManager
    }

    static func defaultDirectory(base: URL) -> URL {
        base.appendingPathComponent("bodies", isDirectory: true)
    }

    func url(forRequestId id: UUID, part: Part = .response) -> URL {
        directory.appendingPathComponent(BinaryBodyStore.key(id, part))
    }

    private static func key(_ id: UUID, _ part: Part) -> String {
        part == .response ? id.uuidString : "\(id.uuidString)-\(part.rawValue)"
    }

    private func url(forKey key: String) -> URL { directory.appendingPathComponent(key) }

    /// Keeps a body's bytes. Returns whether they were kept.
    ///
    /// Refuses anything at or over the whole budget rather than evicting everything to make room
    /// for one body — the same reasoning `CaptureLibrary` uses for an oversized capture.
    @discardableResult
    func keep(_ data: Data, forRequestId id: UUID, part: Part = .response) -> Bool {
        let id = BinaryBodyStore.key(id, part)
        guard !data.isEmpty, data.count <= limitBytes else { return false }
        lock.lock()
        defer { lock.unlock() }

        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url(forKey: id), options: .atomic)
        } catch {
            return false
        }
        // Rewriting the same request replaces its cost rather than adding to it.
        if let existing = order.firstIndex(of: id) {
            order.remove(at: existing)
            bytesHeld -= sizes[id] ?? 0
        }
        order.append(id)
        sizes[id] = data.count
        bytesHeld += data.count

        // Oldest first: the tester is looking at the newest request, and an old body is the one
        // they are least likely to open.
        while bytesHeld > limitBytes, let oldest = order.first {
            order.removeFirst()
            bytesHeld -= sizes.removeValue(forKey: oldest) ?? 0
            try? fileManager.removeItem(at: url(forKey: oldest))
        }
        return true
    }

    func data(forRequestId id: UUID, part: Part = .response) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return try? Data(contentsOf: url(forRequestId: id, part: part))
    }

    /// The whole body as text, when it was longer than its preview and kept (ios-147): what the
    /// detail shows and beautifies, and what cURL is built from. `nil` means the preview is whole.
    /// Kept at the 1 MB limit, the payload went on past it, and the text ends "…" to say so.
    func text(forRequestId id: UUID, part: Part) -> String? {
        guard let data = data(forRequestId: id, part: part),
              let text = TrafficInterceptor.utf8Text(data, limit: TrafficInterceptor.fullBodyLimitBytes)
        else { return nil }
        return data.count >= TrafficInterceptor.fullBodyLimitBytes ? text + "…" : text
    }

    /// Cleared with the buffer these belong to (FR-035a). Missing is success — the goal is "no
    /// bytes remain".
    func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        for key in order { try? fileManager.removeItem(at: url(forKey: key)) }
        order = []
        sizes = [:]
        bytesHeld = 0
        try? fileManager.removeItem(at: directory)
    }

    // MARK: - Test seams

    var heldCountForTesting: Int {
        lock.lock()
        defer { lock.unlock() }
        return order.count
    }
    var bytesHeldForTesting: Int {
        lock.lock()
        defer { lock.unlock() }
        return bytesHeld
    }
}

import Foundation

/// File-backed persistence for the device store's durable half.
///
/// Crash reports and the capture library must survive a host-app restart **independently of the
/// ring buffers** (FR-035c). Nothing here shares state with `EphemeralLogStore`, so clearing
/// live logs can never reach durable evidence.
///
/// Encoding is JSON via `Codable` rather than SQLite. `plan.md` says "SQLite/files"; files were
/// chosen because the durable set is small and bounded (crash history plus capture *metadata* —
/// the image bytes live on disk at `localPath`, not in here), and because SQLite would add a
/// dependency to a package whose whole integration promise is "add one dependency, change
/// nothing else" (FR-000b). Revisit if crash history ever grows unbounded.
final class DurableStore {

    private let directory: URL
    private let lock = NSLock()

    /// - Parameter directory: where to persist. Injectable so tests can use a temporary
    ///   directory and simulate a restart by building a second instance over the same path.
    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
    }

    /// The default location: Application Support, which iOS does not purge the way it may purge
    /// Caches. Durable evidence in a purgeable directory would violate FR-035c on a low-storage
    /// device, silently and only sometimes — the worst failure mode available here.
    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("TestlabSDK", isDirectory: true)
    }

    func load<T: Codable>(_ type: T.Type, from file: String) -> [T] {
        lock.lock(); defer { lock.unlock() }
        let url = directory.appendingPathComponent(file)
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([T].self, from: data)) ?? []
    }

    func save<T: Codable>(_ items: [T], to file: String) {
        lock.lock(); defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(items) else { return }
        let url = directory.appendingPathComponent(file)
        // Atomic: a half-written crash history is worse than none, because it reads as valid.
        try? data.write(to: url, options: .atomic)
    }
}

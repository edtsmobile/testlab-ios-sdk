import Foundation

/// The bytes behind the capture library.
///
/// `CaptureLibrary` holds **metadata**; the image itself lives on disk at `localPath` (the
/// 2026-08-03 Decision on JSON persistence: "image bytes live on disk at `localPath`, never in
/// the store"). This type owns those files.
///
/// ## The invariant this exists to hold
///
/// **Metadata gone ⇒ bytes gone.** `CaptureLibrary` evicts to honour the 500 MB cap (FR-047), and
/// if the file is not deleted with the record the library reports itself under cap while the disk
/// fills without limit — a leak that is invisible from inside the SDK, grows with use, and lands
/// on the tester's device rather than ours. Wiring deletion through the library instead of asking
/// every caller to remember is what makes it impossible to forget.
final class CaptureFileStore {

    private let directory: URL
    private let fileManager: FileManager

    init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        self.fileManager = fileManager
    }

    /// Where a capture's bytes live. Under Application Support with the rest of the durable set,
    /// never Caches — iOS may purge Caches, and evidence that vanishes under storage pressure is
    /// the FR-035c failure the 2026-08-03 Decision calls out.
    static func defaultDirectory(base: URL) -> URL {
        base.appendingPathComponent("captures", isDirectory: true)
    }

    /// Where a capture of this type lives. A recording is `.mp4`, because AVFoundation reads the
    /// container from the extension and would refuse a movie named `.png` (ios-060).
    func url(forCaptureId id: UUID, type: ScreenCapture.CaptureType = .screenshot) -> URL {
        directory.appendingPathComponent("\(id.uuidString).\(type == .recording ? "mp4" : "png")")
    }

    /// The file a capture's bytes are actually in, whichever type wrote them. Readers that only
    /// have an id (media transfer, delete, the sweep) go through this.
    func url(forCaptureId id: UUID) -> URL {
        let movie = url(forCaptureId: id, type: .recording)
        return fileManager.fileExists(atPath: movie.path) ? movie : url(forCaptureId: id, type: .screenshot)
    }

    /// Where a recording is compiled to before it becomes a capture: the directory exists.
    func prepareURL(forCaptureId id: UUID, type: ScreenCapture.CaptureType) throws -> URL {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return url(forCaptureId: id, type: type)
    }

    /// Writes bytes for a capture and returns their location and size.
    @discardableResult
    func write(_ data: Data, forCaptureId id: UUID) throws -> (url: URL, byteSize: Int) {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = url(forCaptureId: id, type: .screenshot)
        // Atomic: a half-written PNG read back later is a corrupt image presented as evidence.
        try data.write(to: destination, options: .atomic)
        return (destination, data.count)
    }

    /// Deletes a capture's bytes. Missing is success — the goal is "no bytes remain", and a file
    /// already gone satisfies it.
    /// The bytes on disk, or `nil` if the file is gone. Read on demand rather than held: a capture
    /// is megabytes, and the library holds only metadata (the 2026-08-03 persistence Decision).
    func data(for captureId: UUID) -> Data? {
        try? Data(contentsOf: url(forCaptureId: captureId))
    }

    func delete(captureId: UUID) {
        for type in [ScreenCapture.CaptureType.screenshot, .recording] {
            try? fileManager.removeItem(at: url(forCaptureId: captureId, type: type))
        }
    }

    func delete(captureIds: [UUID]) {
        captureIds.forEach(delete(captureId:))
    }

    func exists(captureId: UUID) -> Bool {
        fileManager.fileExists(atPath: url(forCaptureId: captureId).path)
    }

    /// Bytes on disk that no retained capture claims.
    ///
    /// Belt and braces for the invariant above: a crash between writing the file and persisting
    /// the metadata (or an older build that leaked) leaves an orphan no eviction will ever reach,
    /// because eviction only knows about records. Swept at start.
    func removeOrphans(keeping retained: Set<UUID>) {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else {
            return
        }
        for name in names {
            let id = UUID(uuidString: (name as NSString).deletingPathExtension)
            // A file whose name is not a capture id was not written by us; leave it alone rather
            // than deleting something unexplained from the host's container.
            guard let id = id, !retained.contains(id) else { continue }
            delete(captureId: id)
        }
    }
}

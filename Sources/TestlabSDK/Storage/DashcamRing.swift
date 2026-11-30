import Foundation

/// The crash dashcam's last seconds, **on disk** (ios-060).
///
/// A ring of JPEG frames, one file each. Its whole job is to be complete *before* a crash, because
/// a crash can do no work: a signal handler may only call async-signal-safe functions, so it cannot
/// encode, allocate or write a video. What a crash leaves behind is therefore whatever this ring
/// already holds, and the next launch turns it into a video (EX-001 Findings 5 and 6).
///
/// - Each frame is written to a temporary name and renamed, so the only frame a crash can lose is
///   the one being written, and never as a truncated file that reads as a frame.
/// - The frame that falls out of the window is deleted as the new one lands, so the ring never
///   holds more than `capacity` frames.
/// - Frame order is in the file name (`f-00000042.jpg`), not in any index a crash could leave
///   stale.
///
/// Not thread-safe by itself: the recorder calls it from one serial queue.
final class DashcamRing {

    let directory: URL
    let capacity: Int
    private let fileManager: FileManager
    private var sequence = 0
    /// When this ring last took a frame, real or repeated. In memory: the filler asks ten times a
    /// second, and the disk need not answer that.
    private(set) var lastWritten: Date?

    init(directory: URL, capacity: Int, fileManager: FileManager = .default) {
        self.directory = directory
        self.capacity = max(1, capacity)
        self.fileManager = fileManager
    }

    static func defaultDirectory(base: URL) -> URL {
        base.appendingPathComponent("dashcam", isDirectory: true)
    }

    /// Where the rings claimed for crashes wait to be compiled, one directory per crash id.
    static func claimsDirectory(base: URL) -> URL {
        base.appendingPathComponent("dashcam-claims", isDirectory: true)
    }

    static func frameName(_ sequence: Int) -> String { String(format: "f-%08d.jpg", sequence) }

    /// Adds one frame and drops the one that fell out of the window.
    func append(_ jpeg: Data) {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        sequence += 1
        let final = directory.appendingPathComponent(DashcamRing.frameName(sequence))
        let temporary = directory.appendingPathComponent(".tmp-\(sequence)")
        guard (try? jpeg.write(to: temporary)) != nil else { return }
        try? fileManager.removeItem(at: final)
        try? fileManager.moveItem(at: temporary, to: final)
        lastWritten = Date()
        dropOverflow()
    }

    /// The newest frame again, as the next one (ios-082). ReplayKit sends nothing while the screen
    /// is still, and a clip compiled at a fixed rate would play a still minute as an instant. A
    /// **hard link**, so a repeat costs a directory entry and no bytes; a copy only if linking fails.
    func repeatLast() {
        guard sequence > 0 else { return }
        let last = directory.appendingPathComponent(DashcamRing.frameName(sequence))
        guard fileManager.fileExists(atPath: last.path) else { return }
        sequence += 1
        let next = directory.appendingPathComponent(DashcamRing.frameName(sequence))
        try? fileManager.removeItem(at: next)
        if (try? fileManager.linkItem(at: last, to: next)) == nil {
            try? fileManager.copyItem(at: last, to: next)
        }
        lastWritten = Date()
        dropOverflow()
    }

    private func dropOverflow() {
        if sequence > capacity {
            try? fileManager.removeItem(
                at: directory.appendingPathComponent(DashcamRing.frameName(sequence - capacity))
            )
        }
    }

    /// The frames in `directory`, oldest first. Leftover temporaries are not frames.
    static func frames(in directory: URL, fileManager: FileManager = .default) -> [URL] {
        ((try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("f-") && $0.pathExtension == "jpg" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    var frames: [URL] { DashcamRing.frames(in: directory, fileManager: fileManager) }

    /// When the newest frame was written: what a crash is matched against.
    var lastFrameDate: Date? {
        frames.last.flatMap {
            (try? fileManager.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date
        }
    }

    /// Empties the ring and starts numbering again.
    func clear() {
        try? fileManager.removeItem(at: directory)
        sequence = 0
    }

    /// Hands the whole ring to a crash: moved, not copied, so it is a single rename and the new
    /// recording can start on an empty ring at once. `nil` if there was nothing to claim.
    func claim(for crashId: UUID, claimsDirectory: URL) -> URL? {
        guard !frames.isEmpty else { return nil }
        try? fileManager.createDirectory(at: claimsDirectory, withIntermediateDirectories: true)
        let destination = claimsDirectory.appendingPathComponent(crashId.uuidString, isDirectory: true)
        try? fileManager.removeItem(at: destination)
        guard (try? fileManager.moveItem(at: directory, to: destination)) != nil else { return nil }
        sequence = 0
        return destination
    }
}

#if canImport(UIKit)
import UIKit

/// Brings an image the tester chose from their photo library into a bug report (ios-078).
///
/// **Ephemeral until the report is filed (ios-104, Android `23df289`).** The bytes are written
/// where the library keeps its files, but no record is added. So the import is not in the library,
/// is not counted against its cap, and can't evict anything. Filing the report adds the record
/// (`source: .imported`) and attaches it in one step. Backing out deletes the file. If the app dies
/// first, the library's start-up orphan sweep removes it, because no record claims it.
///
/// **Images only, unlike Android**, which imports video as well. A video would land here as
/// `.recording`, and no `.recording` may exist until EX-001 concludes — the 2026-08-03 Decision
/// and FR-050b's no-inert-affordances rule. The picker is configured to offer only images rather
/// than accepting a video and failing after the tester picked one.
enum MediaImporter {

    enum Failure: Error, Equatable {
        case notAnImage
        case couldNotWriteFile(String)
    }

    /// Writes the bytes and returns the capture that will reference them. No record is added.
    ///
    /// The bytes are re-encoded as PNG rather than copied: what the picker hands over may be HEIC
    /// or a live photo's still, and a capture's whole contract is that `localPath` points at
    /// something the preview and the desktop can read.
    static func importImage(
        _ image: UIImage,
        screenContext: String,
        sessionId: UUID?,
        store: DeviceStore,
        now: Date = Date()
    ) -> Result<ScreenCapture, Failure> {
        guard let data = image.pngData() else { return .failure(.notAnImage) }

        let id = UUID()
        let written: (url: URL, byteSize: Int)
        do {
            written = try store.captures.files.write(data, forCaptureId: id)
        } catch {
            return .failure(.couldNotWriteFile(error.localizedDescription))
        }

        return .success(ScreenCapture(
            captureId: id,
            type: .screenshot,
            sessionId: sessionId,
            deviceId: TestlabSDKCore.shared.deviceId,
            screenContext: screenContext,
            appBuild: CrashCapture.appBuild,
            capturedAt: now,
            byteSize: written.byteSize,
            localPath: written.url.path,
            source: .imported
        ))
    }

    /// Gives each ephemeral capture its record, just before its report is filed and attaches it.
    /// That is imports and, since ios-114, the speed dial's auto-evidence screenshot: the same
    /// lifecycle, so the same two calls.
    ///
    /// ponytail: if the library can't make room (full of attached evidence), that import files
    /// as an id with no record, as an evicted capture does, and the start-up sweep takes its
    /// bytes. Surface it to the tester if a full library is ever seen in practice.
    static func file(_ captures: [ScreenCapture], store: DeviceStore) {
        for capture in captures where capture.source.isEphemeral {
            _ = try? store.captures.add(capture)
        }
    }

    /// Deletes the bytes of ephemeral captures that never got a record, i.e. from a report that
    /// was not filed, or taken off one. Anything the library holds is left alone, so this is safe
    /// on every way out.
    static func discardUnfiled(_ captures: [ScreenCapture], store: DeviceStore) {
        let filed = Set(store.captures.all.map(\.captureId))
        store.captures.files.delete(captureIds: captures
            .filter { $0.source.isEphemeral && !filed.contains($0.captureId) }
            .map(\.captureId))
    }
}

#endif

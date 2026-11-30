#if canImport(UIKit)
import UIKit
import AVFoundation

/// A capture's picture, for any row that shows one (ios-126).
///
/// A screenshot is its own picture. A recording (ios-060) is an MP4, which `UIImage` cannot open,
/// so its picture is **its first frame**, read with `AVAssetImageGenerator` off main. Frames are
/// cached by path so a list does not re-decode a movie every time a row scrolls back in. The
/// library row, the bug report's attachment row and the crash video card all come through here,
/// so there is one rule for what a recording looks like.
enum CaptureThumbnail {

    private static let cache = NSCache<NSString, UIImage>()
    /// Which capture a view was last asked to show, so a late frame for a reused row is dropped.
    /// An associated object, not `accessibilityIdentifier`, which belongs to VoiceOver and tests.
    private static var pathKey = 0

    private static func setPath(_ path: String, on view: UIImageView) {
        objc_setAssociatedObject(view, &pathKey, path, .OBJC_ASSOCIATION_COPY_NONATOMIC)
    }

    private static func path(of view: UIImageView) -> String? {
        objc_getAssociatedObject(view, &pathKey) as? String
    }
    private static let queue = DispatchQueue(label: "com.testlabsdk.thumbnails", qos: .userInitiated)

    /// Sets `imageView`'s image for `capture`: at once for a screenshot or a cached frame, a
    /// moment later for a recording's first frame. A reused view that has moved on to another
    /// capture by then is left alone.
    static func load(_ capture: ScreenCapture, into imageView: UIImageView, completion: ((UIImage?) -> Void)? = nil) {
        let path = capture.localPath
        setPath(path, on: imageView)
        guard capture.type == .recording else {
            let image = UIImage(contentsOfFile: path)
            imageView.image = image
            completion?(image)
            return
        }
        if let cached = cache.object(forKey: path as NSString) {
            imageView.image = cached
            completion?(cached)
            return
        }
        imageView.image = nil
        queue.async {
            let image = firstFrame(of: URL(fileURLWithPath: path))
            if let image = image { cache.setObject(image, forKey: path as NSString) }
            DispatchQueue.main.async {
                guard CaptureThumbnail.path(of: imageView) == path else { return }
                imageView.image = image
                completion?(image)
            }
        }
    }

    static func firstFrame(of url: URL) -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        return (try? generator.copyCGImage(at: .zero, actualTime: nil)).map(UIImage.init(cgImage:))
    }

    /// `0:10` for a recording's length, as the crash card and the library row both say it.
    static func duration(_ capture: ScreenCapture) -> String {
        let seconds = Int((Double(capture.durationMs ?? 0) / 1000).rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
#endif

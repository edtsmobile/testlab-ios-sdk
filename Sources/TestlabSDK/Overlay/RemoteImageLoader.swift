#if canImport(UIKit)
import ImageIO
import UIKit

/// Fetches the pictures a response body points at (ios-171), for the thumbnail strip and the
/// preview sheet. Android hands the same URLs to Coil.
///
/// **The SDK's own network client, so it never captures itself** (the 2026-08-10 Decision): its
/// session strips `TrafficInterceptor` exactly as `WebSocketTransport` does. Without that, opening
/// a detail screen with twenty thumbnails would add twenty requests to the very list the tester is
/// reading, each of which could be opened, and would fetch its own thumbnails.
///
/// Decoded images are kept in memory only, under a byte budget: a strip scrolled back and forth
/// must not refetch, and nothing here is evidence worth a file on disk.
final class RemoteImageLoader {

    static let shared = RemoteImageLoader()

    typealias Fetch = (URL, @escaping (Data?) -> Void) -> Void

    /// The network, replaceable so a test can answer without one. Calls back on any queue with the
    /// body of a 2xx response, or `nil`.
    var fetch: Fetch

    /// The session `fetch` uses by default, exposed so a test can assert what it is built from.
    let session: URLSession

    private let cache = NSCache<NSString, UIImage>()

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = (configuration.protocolClasses ?? []).filter {
            $0 != TrafficInterceptor.self
        }
        configuration.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: configuration)
        self.session = session
        fetch = { url, completion in
            session.dataTask(with: url) { data, response, _ in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                completion((200..<300).contains(status) ? data : nil)
            }.resume()
        }
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    /// The picture at `urlString`, on the main queue: at once when it is cached, otherwise when
    /// it arrives. `nil` when the URL does not parse, the request fails, or the bytes are not an
    /// image UIKit can draw (an SVG, for one).
    ///
    /// - Parameter maxPixelSize: downsamples to this many pixels on the longer side, for a
    ///   thumbnail. A 4000 px product shot drawn 64 pt wide would otherwise hold ~60 MB decoded.
    func load(
        _ urlString: String, maxPixelSize: CGFloat? = nil,
        completion: @escaping (UIImage?) -> Void
    ) {
        let key = "\(maxPixelSize.map { Int($0) } ?? 0)|\(urlString)" as NSString
        if let cached = cache.object(forKey: key) {
            completion(cached)
            return
        }
        guard let url = URL(string: urlString) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        fetch(url) { [weak self] data in
            let image = data.flatMap { Self.decode($0, maxPixelSize: maxPixelSize) }
            if let image = image {
                let pixels = image.size.width * image.size.height * image.scale * image.scale
                self?.cache.setObject(image, forKey: key, cost: Int(pixels * 4))
            }
            DispatchQueue.main.async { completion(image) }
        }
    }

    static func decode(_ data: Data, maxPixelSize: CGFloat?) -> UIImage? {
        guard let maxPixelSize = maxPixelSize else { return UIImage(data: data) }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            return nil
        }
        return UIImage(cgImage: thumbnail)
    }

    // MARK: - Test seams

    func removeAllForTesting() { cache.removeAllObjects() }
}

#endif

import Foundation
#if canImport(AVFoundation)
import AVFoundation
import CoreGraphics
import ImageIO

/// Turns a dashcam ring into an MP4 on the launch after a crash (ios-060).
///
/// H.264 through `AVAssetWriter`, which is there at the iOS 13 floor. It decodes with ImageIO and
/// draws with Core Graphics rather than UIKit, because this runs on a background queue and has
/// no business touching UIKit. Every frame is scaled into the first frame's size, and the size is
/// made even, which H.264 requires.
///
/// Never on main: compiling a hundred frames took 0.6–1.2 s on an iPhone 15 Pro Max
/// (EX-001 Findings 5 and 6).
enum DashcamCompiler {

    enum Failure: Error, Equatable {
        case noFrames
        case writer(String)
    }

    /// - Returns: the clip's duration in milliseconds.
    static func compile(frames: [URL], fps: Int, to destination: URL) -> Result<Int, Failure> {
        let images = frames.compactMap(image(at:))
        guard let first = images.first else { return .failure(.noFrames) }
        let width = max(2, first.width & ~1)
        let height = max(2, first.height & ~1)

        try? FileManager.default.removeItem(at: destination)
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        } catch {
            return .failure(.writer("\(error)"))
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        guard writer.canAdd(input) else { return .failure(.writer("cannot add input")) }
        writer.add(input)
        guard writer.startWriting() else {
            return .failure(.writer(writer.error.map { "\($0)" } ?? "startWriting"))
        }
        writer.startSession(atSourceTime: .zero)

        let rate = CMTimeScale(max(1, fps))
        for (index, image) in images.enumerated() {
            while !input.isReadyForMoreMediaData { usleep(2_000) }
            guard let buffer = pixelBuffer(for: image, width: width, height: height, pool: adaptor.pixelBufferPool) else {
                continue
            }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: rate))
        }
        input.markAsFinished()
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        guard writer.status == .completed else {
            return .failure(.writer(writer.error.map { "\($0)" } ?? "status \(writer.status.rawValue)"))
        }
        return .success(images.count * 1000 / max(1, fps))
    }

    private static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func pixelBuffer(
        for image: CGImage, width: Int, height: Int, pool: CVPixelBufferPool?
    ) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        if let pool = pool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        } else {
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32ARGB, nil, &buffer)
        }
        guard let pixels = buffer else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels
    }
}
#endif

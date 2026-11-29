import Foundation
import ImageIO
import CoreGraphics

/// Turns whatever ImageIO can read (PNG, JPEG, HEIC, WebP, TIFF, GIF first frame...) into one PNG whose longer
/// side is at most `maxSide`, honouring EXIF orientation. Bounds the bytes that cross an SSH link.
enum ImageTranscoder {
    static let maxSide = 1600

    enum Failure: Error, Equatable { case notAnImage, encodeFailed }

    static func png(from data: Data, maxSide: Int = maxSide) throws -> LoadedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { throw Failure.notAnImage }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceShouldCache: false,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure.notAnImage
        }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else {
            throw Failure.encodeFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.encodeFailed }
        return LoadedImage(png: out as Data, width: image.width, height: image.height)
    }
}

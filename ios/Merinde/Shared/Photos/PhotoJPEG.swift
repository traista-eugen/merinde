import CoreGraphics
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Makes the JPEG that the server takes ([Photos](../../../../docs/api.md#photos)) out of any picture: upright, in sRGB,
/// at most 2048 px on a side, not progressive, and without metadata, so no place and no time.
enum PhotoJPEG {
    static let maxSide = 2048
    static let maxBytes = 4_000_000

    /// A picture from a file, HEIC and panoramas too, upright. Read at the smaller size at once: a panorama wouldn't fit in
    /// memory. Nil when it isn't a picture.
    static func picture(from data: Data, maxSide: Int = maxSide) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ] as CFDictionary)
    }

    /// From the camera, which gives it lying on its side with a note how to turn it.
    static func picture(from photo: UIImage, maxSide: Int = maxSide) -> CGImage? {
        let pixels = CGSize(width: photo.size.width * photo.scale, height: photo.size.height * photo.scale)
        let size = fitting(pixels, maxSide: maxSide)
        guard let context = context(size) else { return nil }
        // UIKit draws from the top.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        photo.draw(in: CGRect(origin: .zero, size: size))
        UIGraphicsPopContext()
        return context.makeImage()
    }

    /// `crop` is in shares of the picture, from its top left corner.
    static func data(_ picture: CGImage, crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), maxSide: Int = maxSide) -> Data? {
        let size = CGSize(width: picture.width, height: picture.height)
        let part = CGRect(x: crop.minX * size.width, y: crop.minY * size.height, width: crop.width * size.width, height: crop.height * size.height)
            .integral.intersection(CGRect(origin: .zero, size: size))
        guard !part.isEmpty, let cut = picture.cropping(to: part) else { return nil }
        let fitted = fitting(part.size, maxSide: maxSide)
        // Drawn anew, so that nothing of the file it came from is left.
        guard let context = context(fitted) else { return nil }
        context.draw(cut, in: CGRect(origin: .zero, size: fitted))
        guard let image = context.makeImage() else { return nil }
        // A picture with a lot of detail can be too large at the usual quality.
        return [0.8, 0.6, 0.4, 0.2].lazy.compactMap { encoded(image, quality: $0) }.first { $0.count <= maxBytes }
    }

    private static func fitting(_ size: CGSize, maxSide: Int) -> CGSize {
        let scale = min(1, CGFloat(maxSide) / max(size.width, size.height, 1))
        return CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    }

    private static func context(_ size: CGSize) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.interpolationQuality = .high
        // Behind a screenshot with see-through corners.
        context?.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context?.fill(CGRect(origin: .zero, size: size))
        return context
    }

    private static func encoded(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: false],
        ] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

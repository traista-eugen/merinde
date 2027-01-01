import ImageIO
import UIKit

/// Makes a photo ready for the backend: a plain, upright JPEG of a readable size, without where and when it was taken.
enum ReceiptPhoto {
    static let most = 4
    /// The backend takes no more on the long side.
    static let longSide: CGFloat = 2048
    /// The backend takes 6 MB of base64 for all photos together, and base64 is a third larger.
    static let bytesTogether = 4_300_000

    /// A picture from the photo library, which may be HEIC. Nil when it isn't one.
    static func picture(from data: Data) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: longSide,
            // Turned as it was taken: the backend drops what says so.
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }

    /// The photos to send, as small as all of them together have to be.
    static func jpegs(of pictures: [UIImage]) -> [Data] {
        pictures.compactMap { jpeg(of: $0, atMost: bytesTogether / max(pictures.count, 1)) }
    }

    static func jpeg(of picture: UIImage, atMost bytes: Int) -> Data? {
        var side = longSide
        while side >= 512 {
            let drawn = drawn(picture, longSide: side)
            for quality in [0.8, 0.65, 0.5] {
                guard let data = drawn.jpegData(compressionQuality: quality) else { return nil }
                if data.count <= bytes { return data }
            }
            side *= 0.75
        }
        return nil
    }

    /// Drawn anew, so it is upright, in ordinary colours and without metadata.
    private static func drawn(_ picture: UIImage, longSide: CGFloat) -> UIImage {
        let pixels = CGSize(width: picture.size.width * picture.scale, height: picture.size.height * picture.scale)
        let factor = min(1, longSide / max(pixels.width, pixels.height, 1))
        let size = CGSize(width: max(1, (pixels.width * factor).rounded(.down)), height: max(1, (pixels.height * factor).rounded(.down)))
        let format = UIGraphicsImageRendererFormat()
        (format.scale, format.opaque, format.preferredRange) = (1, true, .standard)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            picture.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

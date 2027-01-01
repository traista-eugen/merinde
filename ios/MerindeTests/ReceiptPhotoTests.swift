import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Merinde

/// Photos have to reach the backend as it takes them: JPEG, upright, small enough, and without a place.
final class ReceiptPhotoTests: XCTestCase {
    /// Noise, which JPEG can't make small.
    private func picture(_ width: Int, _ height: Int, noise: Bool = false) -> UIImage {
        var pixels = [UInt8](repeating: 200, count: width * height * 4)
        if noise { for index in pixels.indices { pixels[index] = UInt8.random(in: 0...255) } }
        let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return UIImage(cgImage: context.makeImage()!)
    }

    private func properties(_ data: Data) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil) as! [CFString: Any]
    }

    private func file(_ type: UTType, _ picture: UIImage, _ properties: [CFString: Any]) -> Data {
        let data = NSMutableData()
        let file = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(file, picture.cgImage!, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(file))
        return data as Data
    }

    func testATurnedPhotoWithAPlaceBecomesAPlainUprightJPEG() throws {
        let taken = file(.jpeg, picture(400, 200), [
            kCGImagePropertyOrientation: 6, kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 44.4, kCGImagePropertyGPSLatitudeRef: "N"],
        ])
        XCTAssertNotNil(properties(taken)[kCGImagePropertyGPSDictionary], "Else this proves nothing")
        let sent = ReceiptPhoto.jpegs(of: [try XCTUnwrap(ReceiptPhoto.picture(from: taken))])
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(CGImageSourceGetType(CGImageSourceCreateWithData(sent[0] as CFData, nil)!) as String?, UTType.jpeg.identifier)
        let read = properties(sent[0])
        XCTAssertEqual(read[kCGImagePropertyPixelWidth] as? Int, 200)
        XCTAssertEqual(read[kCGImagePropertyPixelHeight] as? Int, 400)
        XCTAssertTrue([nil, 1].contains(read[kCGImagePropertyOrientation] as? Int))
        XCTAssertNil(read[kCGImagePropertyGPSDictionary])
    }

    func testALongPhotoIsMadeSmaller() throws {
        let read = properties(try XCTUnwrap(ReceiptPhoto.jpegs(of: [picture(1000, 4096)]).first))
        XCTAssertEqual(read[kCGImagePropertyPixelHeight] as? Int, 2048)
        XCTAssertEqual(read[kCGImagePropertyPixelWidth] as? Int, 500)
    }

    func testFourPhotosFitTogether() {
        let noisy = picture(1500, 2048, noise: true)
        let sent = ReceiptPhoto.jpegs(of: Array(repeating: noisy, count: 4))
        XCTAssertEqual(sent.count, 4)
        XCTAssertLessThanOrEqual(sent.reduce(0) { $0 + $1.base64EncodedString().count }, 6_000_000)
    }

    func testWhatIsNotAPictureIsNone() {
        XCTAssertNil(ReceiptPhoto.picture(from: Data("hello".utf8)))
    }
}

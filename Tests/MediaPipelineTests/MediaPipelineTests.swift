import CoreGraphics
import Foundation
import ImageIO
import MediaPipeline
import UniformTypeIdentifiers
import XCTest

final class MediaPipelineTests: XCTestCase {
    func testImagePipelineDecodesDownscalesAndReadsHeaderSize() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "media-pipeline-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let sourceURL = root.appending(path: "source.png")
        try writeSolidPNG(width: 240, height: 120, to: sourceURL)

        let header = ImagePipeline.headerSize(of: sourceURL)
        XCTAssertEqual(header, CGSize(width: 240, height: 120))

        let decoded = await ImagePipeline.decode(at: sourceURL, covering: CGSize(width: 120, height: 60))
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.image.width, 120)
        XCTAssertEqual(decoded?.image.height, 60)
        XCTAssertEqual(decoded?.shouldCacheToDisk, true)

        let diskDecoded = ImagePipeline.decodeDiskImage(at: sourceURL)
        XCTAssertEqual(diskDecoded?.width, 240)
        XCTAssertEqual(diskDecoded?.height, 120)
    }

    private func writeSolidPNG(width: Int, height: Int, to url: URL) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        context.setFillColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}

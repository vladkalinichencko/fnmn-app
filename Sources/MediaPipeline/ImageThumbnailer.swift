import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageThumbnailer {
    public static func writeThumbnail(
        of picture: URL,
        to destination: URL,
        maxPixelSize: Int = 800,
        compressionQuality: Double = 0.8
    ) throws {
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let imageSource = CGImageSourceCreateWithURL(picture as CFURL, nil),
              let thumbnailImage = CGImageSourceCreateThumbnailAtIndex(
                  imageSource,
                  0,
                  thumbnailOptions as CFDictionary
              ) else {
            return
        }

        let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(thumbnailImage.alphaInfo)
        let imageTypeIdentifier = (isOpaque ? UTType.jpeg : UTType.png).identifier as CFString
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        guard let imageDestination = CGImageDestinationCreateWithURL(
            destination as CFURL,
            imageTypeIdentifier,
            1,
            nil
        ) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
        }
        CGImageDestinationAddImage(
            imageDestination,
            thumbnailImage,
            [kCGImageDestinationLossyCompressionQuality: compressionQuality] as CFDictionary
        )
        guard CGImageDestinationFinalize(imageDestination) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
        }
    }
}

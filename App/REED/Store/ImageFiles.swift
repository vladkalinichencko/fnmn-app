import CryptoKit
import ImageIO
import SwiftUI
import UIKit

enum ImageFiles {
    nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()
    private static let diskFolder = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "REED/thumbs")

    @concurrent
    static func pixelSize(of url: URL) async -> CGSize? {
        headerSize(of: url)
    }

    nonisolated static func headerSize(of url: URL) -> CGSize? {
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
              let imageProperties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
              let pixelWidth = imageProperties[kCGImagePropertyPixelWidth] as? CGFloat,
              let pixelHeight = imageProperties[kCGImagePropertyPixelHeight] as? CGFloat,
              pixelWidth > 0,
              pixelHeight > 0 else {
            return nil
        }

        let exifOrientation = imageProperties[kCGImagePropertyOrientation] as? UInt32 ?? 1
        return exifOrientation >= 5
            ? CGSize(width: pixelHeight, height: pixelWidth)
            : CGSize(width: pixelWidth, height: pixelHeight)
    }

    @concurrent
    static func picture(at url: URL, covering pixels: CGSize) async -> UIImage? {
        let cacheKey = "\(url.path)#\(Int(pixels.width))x\(Int(pixels.height))" as NSString
        if let cachedImage = cache.object(forKey: cacheKey) {
            return cachedImage
        }

        let isThumbnailSize = max(pixels.width, pixels.height) <= 1024
        if isThumbnailSize, let diskCachedImage = diskImage(key: cacheKey) {
            cache.setObject(diskCachedImage, forKey: cacheKey, cost: pixelCost(diskCachedImage))
            return diskCachedImage
        }

        guard let naturalPixelSize = await pixelSize(of: url) else {
            return nil
        }

        let downscaleFactor = min(
            max(pixels.width / naturalPixelSize.width, pixels.height / naturalPixelSize.height),
            1
        )
        let maxPixelDimension = Int((max(naturalPixelSize.width, naturalPixelSize.height) * downscaleFactor).rounded(.up))
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }

        let renderedImage = UIImage(cgImage: cgImage)
        cache.setObject(renderedImage, forKey: cacheKey, cost: cgImage.bytesPerRow * cgImage.height)
        if isThumbnailSize {
            writeDisk(renderedImage, key: cacheKey)
        }
        return renderedImage
    }

    private nonisolated static func pixelCost(_ image: UIImage) -> Int {
        guard let cgImage = image.cgImage else {
            return 0
        }
        return cgImage.bytesPerRow * cgImage.height
    }

    private nonisolated static func diskURL(_ key: NSString) -> URL {
        let keyDigest = SHA256.hash(data: Data((key as String).utf8))
            .map { byte in
                String(format: "%02x", byte)
            }
            .joined()
        return diskFolder.appending(path: "\(keyDigest).img")
    }

    private nonisolated static func diskImage(key: NSString) -> UIImage? {
        guard let cachedData = try? Data(contentsOf: diskURL(key)) else {
            return nil
        }
        return UIImage(data: cachedData)
    }

    private nonisolated static func writeDisk(_ image: UIImage, key: NSString) {
        let hasAlphaChannel: Bool
        switch image.cgImage?.alphaInfo {
        case .premultipliedLast, .premultipliedFirst, .last, .first:
            hasAlphaChannel = true
        default:
            hasAlphaChannel = false
        }

        let encodedData = hasAlphaChannel ? image.pngData() : image.jpegData(compressionQuality: 0.9)
        guard let encodedData else {
            return
        }

        try? FileManager.default.createDirectory(at: diskFolder, withIntermediateDirectories: true)
        try? encodedData.write(to: diskURL(key), options: .atomic)
    }
}

struct FileImage: View {
    let url: URL
    let contentMode: ContentMode
    @Environment(\.displayScale) private var displayScale
    @State private var viewSize = CGSize.zero
    @State private var renderedImage: UIImage?

    var body: some View {
        Color.clear
            .overlay {
                if let renderedImage {
                    Image(uiImage: renderedImage)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                }
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { measuredSize in
                viewSize = measuredSize
            }
            .task(id: thumbnailRequest) {
                guard thumbnailRequest.pixels.width > 0, thumbnailRequest.pixels.height > 0 else {
                    return
                }
                renderedImage = await ImageFiles.picture(at: url, covering: thumbnailRequest.pixels)
            }
    }

    private var thumbnailRequest: Request {
        func alignedPixels(_ points: CGFloat) -> CGFloat {
            ((points * displayScale) / 128).rounded(.up) * 128
        }

        return Request(
            url: url,
            pixels: CGSize(
                width: alignedPixels(viewSize.width),
                height: alignedPixels(viewSize.height)
            )
        )
    }

    private struct Request: Equatable {
        let url: URL
        let pixels: CGSize
    }
}

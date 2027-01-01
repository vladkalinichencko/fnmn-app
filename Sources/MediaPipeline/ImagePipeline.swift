import CoreGraphics
import Foundation
import ImageIO

public struct ImageFetcher: @unchecked Sendable {
    public static let shared = ImageFetcher(session: .shared)
    let session: URLSession

    public init(session: URLSession) {
        self.session = session
    }
}

public enum ImagePipeline {
    public struct DecodedBitmap: @unchecked Sendable {
        public let image: CGImage
        public let shouldCacheToDisk: Bool

        public init(image: CGImage, shouldCacheToDisk: Bool) {
            self.image = image
            self.shouldCacheToDisk = shouldCacheToDisk
        }
    }

    public static func decode(
        at url: URL,
        covering pixels: CGSize?,
        fetcher: ImageFetcher = .shared
    ) async -> DecodedBitmap? {
        guard !Task.isCancelled else {
            return nil
        }
        let source: CGImageSource?
        if url.isFileURL {
            source = CGImageSourceCreateWithURL(url as CFURL, nil)
        } else {
            guard let data = await fetchRemoteData(from: url, session: fetcher.session), !Task.isCancelled else {
                return nil
            }
            source = CGImageSourceCreateWithData(data as CFData, nil)
        }
        guard !Task.isCancelled,
              let source,
              let natural = headerSize(of: source) else {
            return nil
        }

        let target = pixels ?? natural
        let scale = min(max(target.width / natural.width, target.height / natural.height), 1)
        let maxPixelDimension = Int((max(natural.width, natural.height) * scale).rounded(.up))
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
        ]
        guard !Task.isCancelled,
              let rawImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        let cgImage = materializeBitmap(rawImage) ?? rawImage
        return DecodedBitmap(image: cgImage, shouldCacheToDisk: !url.isFileURL || scale < 0.99)
    }

    public static func decodeDiskImage(at url: URL) -> CGImage? {
        guard let cachedData = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(cachedData as CFData, nil) else {
            return nil
        }
        let decodeOptions: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let rawImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary) else {
            return nil
        }
        return materializeBitmap(rawImage) ?? rawImage
    }

    public static func headerSize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return headerSize(of: source)
    }

    public static func headerSize(of source: CGImageSource) -> CGSize? {
        guard let imageProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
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

    public static func materializeBitmap(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            return nil
        }
        let hasAlpha: Bool
        switch image.alphaInfo {
        case .premultipliedLast, .premultipliedFirst, .last, .first:
            hasAlpha = true
        default:
            hasAlpha = false
        }
        let alphaInfo: CGImageAlphaInfo = hasAlpha ? .premultipliedFirst : .noneSkipFirst
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | alphaInfo.rawValue
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func fetchRemoteData(from url: URL, session: URLSession) async -> Data? {
        if let data = await downloadSuccessData(from: url, session: session) {
            return data
        }
        guard !Task.isCancelled,
              url.host == "i.ytimg.com",
              url.lastPathComponent == "maxresdefault.jpg" else {
            return nil
        }
        let fallbackURL = url.deletingLastPathComponent().appending(path: "mqdefault.jpg")
        return await downloadSuccessData(from: fallbackURL, session: session)
    }

    private static func downloadSuccessData(from url: URL, session: URLSession) async -> Data? {
        guard let (data, response) = try? await session.data(from: url), !Task.isCancelled else {
            return nil
        }
        if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            return nil
        }
        return data
    }
}

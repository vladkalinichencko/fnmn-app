import CryptoKit
import ImageIO
import SwiftUI
import UIKit

enum ImageFiles {
    final class Pipeline: @unchecked Sendable {
        typealias DecodeHandler = @Sendable (URL, CGSize) async -> (image: UIImage, shouldCacheToDisk: Bool)?

        private let cache: NSCache<NSString, UIImage>
        private let diskFolder: URL
        private let coordinator: LoadCoordinator
        private let decodeHandler: DecodeHandler?

        init(
            diskFolder: URL = ImageFiles.defaultDiskFolder,
            maxConcurrentLoads: Int = 4,
            decodeHandler: DecodeHandler? = nil
        ) {
            self.cache = NSCache<NSString, UIImage>()
            self.diskFolder = diskFolder
            self.coordinator = LoadCoordinator(maxConcurrent: maxConcurrentLoads)
            self.decodeHandler = decodeHandler
        }

        func picture(
            at url: URL,
            covering pixels: CGSize,
            session: URLSession = .shared
        ) async -> UIImage? {
            guard !Task.isCancelled else {
                return nil
            }
            let keyString = "\(url.absoluteString)#\(Int(pixels.width))x\(Int(pixels.height))"
            let cacheKey = keyString as NSString
            if let cachedImage = cache.object(forKey: cacheKey) {
                return cachedImage
            }

            let isThumbnailSize = max(pixels.width, pixels.height) <= 1024
            if isThumbnailSize, let diskCachedImage = diskImage(key: cacheKey) {
                cache.setObject(diskCachedImage, forKey: cacheKey, cost: pixelCost(diskCachedImage))
                return diskCachedImage
            }

            return await coordinator.load(key: keyString) {
                guard !Task.isCancelled else {
                    return nil
                }
                let innerKey = keyString as NSString
                if let cachedAgain = self.cache.object(forKey: innerKey) {
                    return cachedAgain
                }
                let decoded: (image: UIImage, shouldCacheToDisk: Bool)?
                if let decodeHandler = self.decodeHandler {
                    decoded = await decodeHandler(url, pixels)
                } else {
                    decoded = await self.defaultDecode(at: url, covering: pixels, session: session)
                }
                guard !Task.isCancelled, let decoded else {
                    return nil
                }
                self.cache.setObject(decoded.image, forKey: innerKey, cost: self.pixelCost(decoded.image))
                if isThumbnailSize && decoded.shouldCacheToDisk && !Task.isCancelled {
                    self.writeDisk(decoded.image, key: innerKey)
                }
                return decoded.image
            }
        }

        func hasDiskCache(for url: URL, covering pixels: CGSize) -> Bool {
            let keyString = "\(url.absoluteString)#\(Int(pixels.width))x\(Int(pixels.height))"
            return FileManager.default.fileExists(atPath: diskURL(keyString as NSString).path)
        }

        private func defaultDecode(
            at url: URL,
            covering pixels: CGSize,
            session: URLSession
        ) async -> (image: UIImage, shouldCacheToDisk: Bool)? {
            guard !Task.isCancelled else {
                return nil
            }
            if url.isFileURL {
                return decodeLocalFile(at: url, covering: pixels)
            }
            return await decodeRemoteURL(url, covering: pixels, session: session)
        }

        private func decodeLocalFile(
            at url: URL,
            covering pixels: CGSize
        ) -> (image: UIImage, shouldCacheToDisk: Bool)? {
            guard !Task.isCancelled,
                  let naturalPixelSize = ImageFiles.headerSize(of: url) else {
                return nil
            }

            let downscaleFactor = min(
                max(pixels.width / naturalPixelSize.width, pixels.height / naturalPixelSize.height),
                1
            )
            let maxPixelDimension = Int((max(naturalPixelSize.width, naturalPixelSize.height) * downscaleFactor).rounded(.up))
            guard !Task.isCancelled,
                  let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                return nil
            }

            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
            ]
            guard !Task.isCancelled,
                  let cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnailOptions as CFDictionary) else {
                return nil
            }

            let wasDownscaled = downscaleFactor < 0.99
            return (UIImage(cgImage: cgImage), wasDownscaled)
        }

        private func decodeRemoteURL(
            _ url: URL,
            covering pixels: CGSize,
            session: URLSession
        ) async -> (image: UIImage, shouldCacheToDisk: Bool)? {
            guard !Task.isCancelled else {
                return nil
            }
            do {
                let (data, response) = try await session.data(from: url)
                guard !Task.isCancelled else {
                    return nil
                }
                if let httpResponse = response as? HTTPURLResponse, !(200 ..< 300).contains(httpResponse.statusCode) {
                    return nil
                }
                guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil) else {
                    return nil
                }
                let maxPixelDimension = max(Int(max(pixels.width, pixels.height).rounded(.up)), 64)
                let thumbnailOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
                ]
                guard !Task.isCancelled,
                      let cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnailOptions as CFDictionary) else {
                    return nil
                }
                return (UIImage(cgImage: cgImage), true)
            } catch {
                return nil
            }
        }

        private func pixelCost(_ image: UIImage) -> Int {
            guard let cgImage = image.cgImage else {
                return 0
            }
            return cgImage.bytesPerRow * cgImage.height
        }

        private func diskURL(_ key: NSString) -> URL {
            let keyDigest = SHA256.hash(data: Data((key as String).utf8))
                .map { byte in
                    String(format: "%02x", byte)
                }
                .joined()
            return diskFolder.appending(path: "\(keyDigest).img")
        }

        private func diskImage(key: NSString) -> UIImage? {
            guard let cachedData = try? Data(contentsOf: diskURL(key)) else {
                return nil
            }
            return UIImage(data: cachedData)
        }

        private func writeDisk(_ image: UIImage, key: NSString) {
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

    private actor LoadCoordinator {
        private struct Entry {
            let task: Task<UIImage?, Never>
            var waiters: Int
        }

        private let maxConcurrent: Int
        private var activeSlots = 0
        private var slotWaiters: [CheckedContinuation<Void, Never>] = []
        private var inFlight: [String: Entry] = [:]

        init(maxConcurrent: Int) {
            self.maxConcurrent = max(maxConcurrent, 1)
        }

        func load(key: String, work: @escaping @Sendable () async -> UIImage?) async -> UIImage? {
            if Task.isCancelled {
                return nil
            }

            let sharedTask: Task<UIImage?, Never>
            if var existing = inFlight[key] {
                existing.waiters += 1
                inFlight[key] = existing
                sharedTask = existing.task
            } else {
                let task = Task<UIImage?, Never> {
                    await self.runBounded(work)
                }
                inFlight[key] = Entry(task: task, waiters: 1)
                sharedTask = task
            }

            return await withTaskCancellationHandler {
                let result = await sharedTask.value
                releaseWaiter(for: key, cancelIfLast: false)
                return Task.isCancelled ? nil : result
            } onCancel: {
                Task {
                    await self.releaseWaiter(for: key, cancelIfLast: true)
                }
            }
        }

        private func releaseWaiter(for key: String, cancelIfLast: Bool) {
            guard var entry = inFlight[key] else {
                return
            }
            entry.waiters -= 1
            if entry.waiters <= 0 {
                inFlight[key] = nil
                if cancelIfLast {
                    entry.task.cancel()
                }
            } else {
                inFlight[key] = entry
            }
        }

        private func runBounded(_ work: @escaping @Sendable () async -> UIImage?) async -> UIImage? {
            guard !Task.isCancelled else {
                return nil
            }
            await acquireSlot()
            defer {
                releaseSlot()
            }
            guard !Task.isCancelled else {
                return nil
            }
            return await work()
        }

        private func acquireSlot() async {
            if activeSlots < maxConcurrent {
                activeSlots += 1
                return
            }
            await withCheckedContinuation { continuation in
                slotWaiters.append(continuation)
            }
        }

        private func releaseSlot() {
            if !slotWaiters.isEmpty {
                let nextWaiter = slotWaiters.removeFirst()
                nextWaiter.resume()
            } else {
                activeSlots = max(activeSlots - 1, 0)
            }
        }
    }

    private static let defaultDiskFolder = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "REED/thumbs")

    static let shared = Pipeline()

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
        await shared.picture(at: url, covering: pixels)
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
                let loadedImage = await ImageFiles.picture(at: url, covering: thumbnailRequest.pixels)
                guard !Task.isCancelled else {
                    return
                }
                renderedImage = loadedImage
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

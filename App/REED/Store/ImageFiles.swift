import CryptoKit
import ImageIO
import SwiftUI
import UIKit

enum ImageFiles {
    final class Pipeline: @unchecked Sendable {
        typealias DecodeHandler = @Sendable (URL, CGSize) async -> (image: UIImage, shouldCacheToDisk: Bool)?

        private let cache: NSCache<NSString, UIImage>
        private let latestByURL: NSCache<NSString, UIImage>
        private let cachedKeysLock = NSLock()
        private var cachedKeysByURL: [String: Set<String>] = [:]
        private let diskFolder: URL
        private let coordinator: LoadCoordinator
        private let decodeHandler: DecodeHandler?
        private var memoryWarning: NSObjectProtocol?

        init(
            diskFolder: URL = ImageFiles.defaultDiskFolder,
            maxConcurrentLoads: Int = 4,
            decodeHandler: DecodeHandler? = nil
        ) {
            self.cache = NSCache<NSString, UIImage>()
            self.latestByURL = NSCache<NSString, UIImage>()
            self.diskFolder = diskFolder
            self.coordinator = LoadCoordinator(maxConcurrent: maxConcurrentLoads)
            self.decodeHandler = decodeHandler
            cache.totalCostLimit = 64 * 1024 * 1024
            latestByURL.totalCostLimit = 64 * 1024 * 1024
            memoryWarning = NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.clearMemoryCache()
            }
        }

        deinit {
            if let memoryWarning {
                NotificationCenter.default.removeObserver(memoryWarning)
            }
        }

        func cachedPicture(at url: URL, covering pixels: CGSize?) -> UIImage? {
            if let pixels {
                let keyString = key(for: url, covering: pixels)
                if let exactImage = cache.object(forKey: keyString as NSString) {
                    return exactImage
                }
            }
            return latestByURL.object(forKey: url.absoluteString as NSString)
        }

        func invalidate(url: URL) {
            let urlKey = url.absoluteString
            latestByURL.removeObject(forKey: urlKey as NSString)
            let trackedKeys: Set<String>
            cachedKeysLock.lock()
            trackedKeys = cachedKeysByURL.removeValue(forKey: urlKey) ?? []
            cachedKeysLock.unlock()

            for trackedKey in trackedKeys {
                cache.removeObject(forKey: trackedKey as NSString)
                try? FileManager.default.removeItem(at: diskURL(trackedKey as NSString))
            }
        }

        private func clearMemoryCache() {
            cache.removeAllObjects()
            latestByURL.removeAllObjects()
            cachedKeysLock.lock()
            cachedKeysByURL.removeAll()
            cachedKeysLock.unlock()
        }

        private func storeInMemory(_ image: UIImage, for url: URL, key keyString: String) {
            let imageCost = pixelCost(image)
            cache.setObject(image, forKey: keyString as NSString, cost: imageCost)
            latestByURL.setObject(image, forKey: url.absoluteString as NSString, cost: imageCost)
            cachedKeysLock.lock()
            cachedKeysByURL[url.absoluteString, default: []].insert(keyString)
            cachedKeysLock.unlock()
        }

        func picture(
            at url: URL,
            covering pixels: CGSize? = nil,
            session: URLSession = .shared
        ) async -> UIImage? {
            guard !Task.isCancelled else {
                return nil
            }
            let keyString = key(for: url, covering: pixels)
            if let cachedImage = cache.object(forKey: keyString as NSString) {
                return cachedImage
            }

            return await coordinator.load(key: keyString) {
                guard !Task.isCancelled else {
                    return nil
                }
                let cacheKey = keyString as NSString
                if let cachedAgain = self.cache.object(forKey: cacheKey) {
                    return cachedAgain
                }
                let isThumbnailSize = pixels.map { max($0.width, $0.height) <= 1024 } ?? false
                if isThumbnailSize, let diskCachedImage = self.diskImage(key: cacheKey) {
                    self.storeInMemory(diskCachedImage, for: url, key: keyString)
                    return diskCachedImage
                }

                let decoded: (image: UIImage, shouldCacheToDisk: Bool)?
                if let pixels, let decodeHandler = self.decodeHandler {
                    decoded = await decodeHandler(url, pixels)
                } else {
                    decoded = await self.defaultDecode(at: url, covering: pixels, session: session)
                }
                guard !Task.isCancelled, let decoded else {
                    return nil
                }
                if pixels != nil {
                    self.storeInMemory(decoded.image, for: url, key: keyString)
                }
                if isThumbnailSize && decoded.shouldCacheToDisk && !Task.isCancelled {
                    self.writeDisk(decoded.image, key: cacheKey)
                }
                return decoded.image
            }
        }

        func hasDiskCache(for url: URL, covering pixels: CGSize) -> Bool {
            let keyString = key(for: url, covering: pixels)
            return FileManager.default.fileExists(atPath: diskURL(keyString as NSString).path)
        }

        private func key(for url: URL, covering pixels: CGSize?) -> String {
            guard let pixels else {
                return "\(url.absoluteString)#original"
            }
            return "\(url.absoluteString)#\(Int(pixels.width))x\(Int(pixels.height))"
        }

        private func defaultDecode(
            at url: URL,
            covering pixels: CGSize?,
            session: URLSession
        ) async -> (image: UIImage, shouldCacheToDisk: Bool)? {
            guard !Task.isCancelled else {
                return nil
            }
            let source: CGImageSource?
            if url.isFileURL {
                source = CGImageSourceCreateWithURL(url as CFURL, nil)
            } else {
                guard let data = await fetchRemoteData(from: url, session: session), !Task.isCancelled else {
                    return nil
                }
                source = CGImageSourceCreateWithData(data as CFData, nil)
            }
            guard !Task.isCancelled,
                  let source,
                  let natural = ImageFiles.headerSize(of: source) else {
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
                  let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
                return nil
            }

            return (UIImage(cgImage: cgImage), !url.isFileURL || scale < 0.99)
        }

        private func fetchRemoteData(from url: URL, session: URLSession) async -> Data? {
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

        private func downloadSuccessData(from url: URL, session: URLSession) async -> Data? {
            guard let (data, response) = try? await session.data(from: url), !Task.isCancelled else {
                return nil
            }
            if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
                return nil
            }
            return data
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
            guard let cachedData = try? Data(contentsOf: diskURL(key)),
                  let source = CGImageSourceCreateWithData(cachedData as CFData, nil) else {
                return nil
            }
            let decodeOptions: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: cgImage)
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
            var waiters: Set<UUID>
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

            let waiter = UUID()
            let sharedTask: Task<UIImage?, Never>
            if var existing = inFlight[key] {
                existing.waiters.insert(waiter)
                inFlight[key] = existing
                sharedTask = existing.task
            } else {
                let task = Task<UIImage?, Never> {
                    await self.runBounded(work)
                }
                inFlight[key] = Entry(task: task, waiters: [waiter])
                sharedTask = task
            }

            return await withTaskCancellationHandler {
                let result = await sharedTask.value
                release(waiter, for: key, cancelIfLast: false)
                return Task.isCancelled ? nil : result
            } onCancel: {
                Task {
                    await self.release(waiter, for: key, cancelIfLast: true)
                }
            }
        }

        private func release(_ waiter: UUID, for key: String, cancelIfLast: Bool) {
            guard var entry = inFlight[key], entry.waiters.remove(waiter) != nil else {
                return
            }
            if entry.waiters.isEmpty {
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

    nonisolated static func headerSize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return headerSize(of: source)
    }

    private nonisolated static func headerSize(of source: CGImageSource) -> CGSize? {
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

    nonisolated static func cachedPicture(at url: URL, covering pixels: CGSize?) -> UIImage? {
        shared.cachedPicture(at: url, covering: pixels)
    }

    nonisolated static func invalidate(url: URL) {
        shared.invalidate(url: url)
    }

    @concurrent
    static func picture(at url: URL, covering pixels: CGSize? = nil) async -> UIImage? {
        await shared.picture(at: url, covering: pixels)
    }
}

struct FileImage<Fallback: View>: View {
    let url: URL
    let contentMode: ContentMode
    private let fallback: (_ isLoading: Bool) -> Fallback
    @Environment(\.displayScale) private var displayScale
    @State private var viewSize = CGSize.zero
    @State private var result: (url: URL, image: UIImage?)?

    init(
        url: URL,
        contentMode: ContentMode,
        @ViewBuilder fallback: @escaping (_ isLoading: Bool) -> Fallback = { _ in Color.clear }
    ) {
        self.url = url
        self.contentMode = contentMode
        self.fallback = fallback
    }

    var body: some View {
        Group {
            if contentMode == .fill {
                Color.clear.overlay {
                    picture
                }
            } else {
                picture.frame(maxWidth: .infinity)
            }
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { measuredSize in
            viewSize = measuredSize
        }
        .task(id: thumbnailRequest) {
            let request = thumbnailRequest
            guard request.pixels.width > 0, contentMode == .fit || request.pixels.height > 0 else {
                return
            }
            let loadedImage = await ImageFiles.picture(at: request.url, covering: request.pixels)
            guard !Task.isCancelled else {
                return
            }
            result = (request.url, loadedImage)
        }
    }

    @ViewBuilder
    private var picture: some View {
        let hasMeasuredSize = viewSize.width > 0 && (contentMode == .fit || viewSize.height > 0)
        let requestedPixels = hasMeasuredSize ? thumbnailRequest.pixels : nil
        let displayedImage: UIImage? = if let result, result.url == url {
            result.image
        } else {
            ImageFiles.cachedPicture(at: url, covering: requestedPixels)
        }
        if let image = displayedImage {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: contentMode)
                .frame(maxWidth: contentMode == .fit && url.isFileURL ? image.size.width : nil)
        } else {
            fallback(result?.url != url)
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
                height: contentMode == .fit ? 0 : alignedPixels(viewSize.height)
            )
        )
    }

    private struct Request: Equatable {
        let url: URL
        let pixels: CGSize
    }
}

import CryptoKit
import ImageIO
import REEDDesignSystem
import SwiftUI
import UIKit

enum ImageFiles {
    final class CachedAsset: @unchecked Sendable {
        let image: UIImage

        init(image: UIImage) {
            self.image = image
        }
    }

    final class Pipeline: @unchecked Sendable {
        typealias DecodeHandler = @Sendable (URL, CGSize) async -> (image: UIImage, shouldCacheToDisk: Bool)?

        private let cache: NSCache<NSString, CachedAsset>
        private let latestByURL: NSCache<NSString, CachedAsset>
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
            self.cache = NSCache<NSString, CachedAsset>()
            self.latestByURL = NSCache<NSString, CachedAsset>()
            self.diskFolder = diskFolder
            self.coordinator = LoadCoordinator(maxConcurrent: maxConcurrentLoads)
            self.decodeHandler = decodeHandler
            #if targetEnvironment(macCatalyst)
            let memoryBudget = 512 * 1024 * 1024
            #else
            let memoryBudget = 160 * 1024 * 1024
            #endif
            cache.totalCostLimit = memoryBudget
            latestByURL.totalCostLimit = memoryBudget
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

        func cachedAsset(at url: URL, covering pixels: CGSize?, exactOnly: Bool = false) -> CachedAsset? {
            if let pixels {
                let keyString = key(for: url, covering: pixels)
                if let exactAsset = cache.object(forKey: keyString as NSString) {
                    return exactAsset
                }
            }
            if exactOnly {
                return nil
            }
            return latestByURL.object(forKey: url.absoluteString as NSString)
        }

        func cachedPicture(at url: URL, covering pixels: CGSize?, exactOnly: Bool = false) -> UIImage? {
            cachedAsset(at: url, covering: pixels, exactOnly: exactOnly)?.image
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

        private func storeInMemory(_ image: UIImage, for url: URL, key keyString: String) -> CachedAsset {
            let asset = CachedAsset(image: image)
            let imageCost = pixelCost(image)
            cache.setObject(asset, forKey: keyString as NSString, cost: imageCost)
            latestByURL.setObject(asset, forKey: url.absoluteString as NSString, cost: imageCost)
            cachedKeysLock.lock()
            cachedKeysByURL[url.absoluteString, default: []].insert(keyString)
            cachedKeysLock.unlock()
            return asset
        }

        func asset(
            at url: URL,
            covering pixels: CGSize? = nil,
            session: URLSession = .shared
        ) async -> CachedAsset? {
            guard !Task.isCancelled else {
                return nil
            }
            let keyString = key(for: url, covering: pixels)
            if let cachedAsset = cache.object(forKey: keyString as NSString) {
                return cachedAsset
            }

            let loadedImage = await coordinator.load(key: keyString) {
                guard !Task.isCancelled else {
                    return nil
                }
                let cacheKey = keyString as NSString
                if let cachedAgain = self.cache.object(forKey: cacheKey) {
                    return cachedAgain.image
                }
                let isThumbnailSize = pixels.map { max($0.width, $0.height) <= 1024 } ?? false
                if isThumbnailSize, let diskCachedImage = self.diskImage(key: cacheKey) {
                    _ = self.storeInMemory(diskCachedImage, for: url, key: keyString)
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
                    _ = self.storeInMemory(decoded.image, for: url, key: keyString)
                }
                if isThumbnailSize && decoded.shouldCacheToDisk && !Task.isCancelled {
                    self.writeDisk(decoded.image, key: cacheKey)
                }
                return decoded.image
            }
            if let cachedAfter = cache.object(forKey: keyString as NSString) {
                return cachedAfter
            }
            guard let loadedImage else {
                return nil
            }
            return CachedAsset(image: loadedImage)
        }

        func picture(
            at url: URL,
            covering pixels: CGSize? = nil,
            session: URLSession = .shared
        ) async -> UIImage? {
            await asset(at: url, covering: pixels, session: session)?.image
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
                  let rawImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
                return nil
            }
            let cgImage = Self.materializeBitmap(rawImage) ?? rawImage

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

        private static let hexAlphabet: [UInt8] = Array("0123456789abcdef".utf8)

        private func diskURL(_ key: NSString) -> URL {
            let digest = SHA256.hash(data: Data((key as String).utf8))
            var bytes = [UInt8]()
            bytes.reserveCapacity(64)
            for byte in digest {
                bytes.append(Self.hexAlphabet[Int(byte >> 4)])
                bytes.append(Self.hexAlphabet[Int(byte & 0x0f)])
            }
            return diskFolder.appending(path: "\(String(decoding: bytes, as: UTF8.self)).img")
        }

        private func diskImage(key: NSString) -> UIImage? {
            guard let cachedData = try? Data(contentsOf: diskURL(key)),
                  let source = CGImageSourceCreateWithData(cachedData as CFData, nil) else {
                return nil
            }
            let decodeOptions: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let rawImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary) else {
                return nil
            }
            let cgImage = Self.materializeBitmap(rawImage) ?? rawImage
            return UIImage(cgImage: cgImage)
        }

        private static func materializeBitmap(_ image: CGImage) -> CGImage? {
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

    nonisolated static func alignedPixels(_ points: CGFloat, displayScale: CGFloat) -> CGFloat {
        ((points * displayScale) / 128).rounded(.up) * 128
    }

    nonisolated static func cardThumbnailPixels(displayScale: CGFloat) -> CGSize {
        let cardPoints = REEDCollectionStack<EmptyView>.cardSize(forWidth: REEDMetrics.cardIdealWidth)
        return CGSize(
            width: alignedPixels(cardPoints.width, displayScale: displayScale),
            height: alignedPixels(cardPoints.height, displayScale: displayScale)
        )
    }

    nonisolated static func cachedAsset(at url: URL, covering pixels: CGSize?, exactOnly: Bool = false) -> CachedAsset? {
        shared.cachedAsset(at: url, covering: pixels, exactOnly: exactOnly)
    }

    nonisolated static func cachedPicture(at url: URL, covering pixels: CGSize?, exactOnly: Bool = false) -> UIImage? {
        shared.cachedPicture(at: url, covering: pixels, exactOnly: exactOnly)
    }

    nonisolated static func invalidate(url: URL) {
        shared.invalidate(url: url)
    }

    @concurrent
    static func asset(at url: URL, covering pixels: CGSize? = nil) async -> CachedAsset? {
        await shared.asset(at: url, covering: pixels)
    }

    @concurrent
    static func picture(at url: URL, covering pixels: CGSize? = nil) async -> UIImage? {
        await shared.picture(at: url, covering: pixels)
    }

    @concurrent
    static func preloadCovers(urls: [URL], displayScale: CGFloat, concurrency: Int = 3) async {
        let targetPixels = cardThumbnailPixels(displayScale: displayScale)
        let pendingURLs = urls.filter { url in
            url.isFileURL && cachedAsset(at: url, covering: targetPixels, exactOnly: true) == nil
        }
        guard !pendingURLs.isEmpty else {
            return
        }
        let maxWorkers = max(min(concurrency, pendingURLs.count), 1)
        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            for _ in 0 ..< maxWorkers {
                let url = pendingURLs[nextIndex]
                nextIndex += 1
                group.addTask(priority: .utility) {
                    _ = await asset(at: url, covering: targetPixels)
                }
            }
            while await group.next() != nil {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                guard nextIndex < pendingURLs.count else {
                    continue
                }
                let url = pendingURLs[nextIndex]
                nextIndex += 1
                group.addTask(priority: .utility) {
                    _ = await asset(at: url, covering: targetPixels)
                }
            }
        }
    }
}

struct FileImage<Fallback: View>: View {
    let url: URL
    let contentMode: ContentMode
    let targetPointSize: CGSize?
    private let fallback: (_ isLoading: Bool) -> Fallback
    @Environment(\.displayScale) private var displayScale
    @State private var viewSize = CGSize.zero
    @State private var result: (url: URL, image: UIImage?)?

    init(
        url: URL,
        contentMode: ContentMode,
        targetPointSize: CGSize? = nil,
        @ViewBuilder fallback: @escaping (_ isLoading: Bool) -> Fallback = { _ in Color.clear }
    ) {
        self.url = url
        self.contentMode = contentMode
        self.targetPointSize = targetPointSize
        self.fallback = fallback
    }

    var body: some View {
        let base = Group {
            if contentMode == .fill {
                Color.clear.overlay {
                    picture
                }
            } else {
                picture.frame(maxWidth: .infinity)
            }
        }
        return Group {
            if targetPointSize != nil {
                base
            } else {
                base.onGeometryChange(for: CGSize.self) { proxy in
                    proxy.size
                } action: { measuredSize in
                    viewSize = measuredSize
                }
            }
        }
        .task(id: thumbnailRequest) {
            let request = thumbnailRequest
            guard request.pixels.width > 0, contentMode == .fit || request.pixels.height > 0 else {
                return
            }
            if ImageFiles.cachedPicture(at: request.url, covering: request.pixels, exactOnly: true) != nil {
                return
            }
            let loadedImage = await ImageFiles.picture(at: request.url, covering: request.pixels)
            guard !Task.isCancelled else {
                return
            }
            result = (request.url, loadedImage)
        }
    }

    private var effectivePointSize: CGSize {
        targetPointSize ?? viewSize
    }

    @ViewBuilder
    private var picture: some View {
        let measured = effectivePointSize
        let hasMeasuredSize = measured.width > 0 && (contentMode == .fit || measured.height > 0)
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

        let measured = effectivePointSize
        return Request(
            url: url,
            pixels: CGSize(
                width: alignedPixels(measured.width),
                height: contentMode == .fit ? 0 : alignedPixels(measured.height)
            )
        )
    }

    private struct Request: Equatable {
        let url: URL
        let pixels: CGSize
    }
}

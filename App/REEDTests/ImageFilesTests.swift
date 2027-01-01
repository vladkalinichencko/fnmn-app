import ImageIO
import os
import MediaPipeline
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import REED

private final class StubImageURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var imageData: Data?
    nonisolated(unsafe) static var requestCount = 0
    private static let lock = NSLock()

    static func reset(data: Data?) {
        lock.lock()
        imageData = data
        requestCount = 0
        lock.unlock()
    }

    static var totalRequests: Int {
        lock.lock()
        let count = requestCount
        lock.unlock()
        return count
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        Self.requestCount += 1
        let data = Self.imageData
        Self.lock.unlock()

        guard let client, let url = request.url else {
            return
        }
        if let data {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: data)
            client.urlProtocolDidFinishLoading(self)
        } else {
            client.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
        }
    }

    override func stopLoading() {
    }
}

final class ImageFilesTests: XCTestCase {
    func testAnUnrotatedPhotoKeepsItsShape() throws {
        let size = try writePhoto(width: 40, height: 20, orientation: 1)
        XCTAssertEqual(ImageFiles.headerSize(of: size), CGSize(width: 40, height: 20))
    }

    func testARotatedPhotoSwapsItsSides() throws {
        let size = try writePhoto(width: 40, height: 20, orientation: 6)
        XCTAssertEqual(ImageFiles.headerSize(of: size), CGSize(width: 20, height: 40))
    }

    func testSingleFlightDeduplicatesConcurrentDecodesForSameKey() async throws {
        let diskRoot = makeTempFolder()
        let decodeCounter = OSAllocatedUnfairLock(initialState: 0)
        let sampleImage = try makeTestImage(width: 20, height: 20)

        let pipeline = ImageFiles.Pipeline(diskFolder: diskRoot, maxConcurrentLoads: 4) { _, _ in
            decodeCounter.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(50))
            return (sampleImage, false)
        }

        let targetURL = diskRoot.appending(path: "same.png")
        let results = await withTaskGroup(of: UIImage?.self) { group in
            for _ in 0 ..< 8 {
                group.addTask {
                    await pipeline.picture(at: targetURL, covering: CGSize(width: 128, height: 128))
                }
            }
            var images: [UIImage?] = []
            for await image in group {
                images.append(image)
            }
            return images
        }

        XCTAssertEqual(results.compactMap(\.self).count, 8)
        XCTAssertEqual(decodeCounter.withLock { $0 }, 1)
    }

    func testBoundedConcurrencyCapsSimultaneousDecodes() async throws {
        let diskRoot = makeTempFolder()
        let tracker = OSAllocatedUnfairLock(initialState: (active: 0, peak: 0))
        let sampleImage = try makeTestImage(width: 20, height: 20)

        let pipeline = ImageFiles.Pipeline(diskFolder: diskRoot, maxConcurrentLoads: 4) { _, _ in
            tracker.withLock { state in
                state.active += 1
                state.peak = max(state.peak, state.active)
            }
            try? await Task.sleep(for: .milliseconds(40))
            tracker.withLock { state in
                state.active -= 1
            }
            return (sampleImage, false)
        }

        await withTaskGroup(of: Void.self) { group in
            for index in 0 ..< 12 {
                let url = diskRoot.appending(path: "item-\(index).png")
                group.addTask {
                    _ = await pipeline.picture(at: url, covering: CGSize(width: 128, height: 128))
                }
            }
        }

        let peakConcurrency = tracker.withLock { $0.peak }
        XCTAssertGreaterThan(peakConcurrency, 0)
        XCTAssertLessThanOrEqual(peakConcurrency, 4)
    }

    func testCancelledTaskSkipsDecodeAndDiskWrite() async throws {
        let diskRoot = makeTempFolder()
        let decodeCounter = OSAllocatedUnfairLock(initialState: 0)
        let sampleImage = try makeTestImage(width: 20, height: 20)

        let pipeline = ImageFiles.Pipeline(diskFolder: diskRoot, maxConcurrentLoads: 4) { _, _ in
            decodeCounter.withLock { $0 += 1 }
            return (sampleImage, true)
        }

        let url = diskRoot.appending(path: "cancelled.png")
        let task = Task<UIImage?, Never> {
            withUnsafeCurrentTask { current in
                current?.cancel()
            }
            return await pipeline.picture(at: url, covering: CGSize(width: 128, height: 128))
        }
        let result = await task.value

        XCTAssertNil(result)
        XCTAssertEqual(decodeCounter.withLock { $0 }, 0)
        XCTAssertFalse(pipeline.hasDiskCache(for: url, covering: CGSize(width: 128, height: 128)))
    }

    func testAlreadySizedLocalImageSkipsRedundantDiskReencode() async throws {
        let diskRoot = makeTempFolder()
        let smallPhoto = try writePhoto(width: 64, height: 64, orientation: 1)
        let pipeline = ImageFiles.Pipeline(diskFolder: diskRoot, maxConcurrentLoads: 4)

        let loaded = await pipeline.picture(at: smallPhoto, covering: CGSize(width: 128, height: 128))
        XCTAssertNotNil(loaded)
        XCTAssertFalse(pipeline.hasDiskCache(for: smallPhoto, covering: CGSize(width: 128, height: 128)))
    }

    func testOldCompletionCannotRemoveReplacementForSameImage() async {
        let diskRoot = makeTempFolder()
        let firstStarted = expectation(description: "Original decode started")
        let firstCancelled = expectation(description: "Original decode cancelled")
        let nextStarted = expectation(description: "Replacement decode started")
        let nextCancelled = expectation(description: "Replacement decode cancelled")
        let release = AsyncStream<Void>.makeStream()
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let pipeline = ImageFiles.Pipeline(diskFolder: diskRoot) { _, _ in
            let attempt = attempts.withLock { count in
                count += 1
                return count
            }
            if attempt == 1 {
                await withTaskCancellationHandler {
                    firstStarted.fulfill()
                    let gate = Task {
                        for await _ in release.stream {
                        }
                    }
                    await gate.value
                } onCancel: {
                    firstCancelled.fulfill()
                }
            } else {
                await withTaskCancellationHandler {
                    nextStarted.fulfill()
                    try? await Task.sleep(for: .seconds(3))
                } onCancel: {
                    nextCancelled.fulfill()
                }
            }
            return nil
        }

        let url = diskRoot.appending(path: "same.png")
        let pixels = CGSize(width: 128, height: 128)
        let first = Task {
            await pipeline.picture(at: url, covering: pixels)
        }
        await fulfillment(of: [firstStarted], timeout: 1)
        first.cancel()
        await fulfillment(of: [firstCancelled], timeout: 1)

        let next = Task {
            await pipeline.picture(at: url, covering: pixels)
        }
        await fulfillment(of: [nextStarted], timeout: 1)
        release.continuation.finish()
        _ = await first.value
        next.cancel()
        await fulfillment(of: [nextCancelled], timeout: 1)
        _ = await next.value
    }

    @MainActor
    func testMemoryWarningEvictsDecodedImages() async throws {
        let diskRoot = makeTempFolder()
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let image = try makeTestImage(width: 20, height: 20)
        let pipeline = ImageFiles.Pipeline(diskFolder: diskRoot) { _, _ in
            attempts.withLock { $0 += 1 }
            return (image, false)
        }
        let url = diskRoot.appending(path: "cover.png")
        let pixels = CGSize(width: 128, height: 128)
        _ = await pipeline.picture(at: url, covering: pixels)
        _ = await pipeline.picture(at: url, covering: pixels)
        XCTAssertEqual(attempts.withLock { $0 }, 1)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        _ = await pipeline.picture(at: url, covering: pixels)
        XCTAssertEqual(attempts.withLock { $0 }, 2)
    }

    func testViewerReceivesOriginalEvenWhenThumbnailIsCached() async throws {
        let pipeline = ImageFiles.Pipeline(diskFolder: makeTempFolder())
        let url = try writePhoto(width: 180, height: 360, orientation: 1)
        let thumbnail = await pipeline.picture(at: url, covering: CGSize(width: 80, height: 0))
        let original = await pipeline.picture(at: url)
        XCTAssertEqual(thumbnail?.size, CGSize(width: 80, height: 160))
        XCTAssertEqual(original?.size, CGSize(width: 180, height: 360))
    }

    func testRemoteCoverUsesBoundedPipelineAndCachesOnDisk() async throws {
        let diskRoot = makeTempFolder()
        let sampleImage = try makeTestImage(width: 120, height: 90)
        let pngBytes = try XCTUnwrap(sampleImage.pngData())
        StubImageURLProtocol.reset(data: pngBytes)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubImageURLProtocol.self]
        let session = URLSession(configuration: configuration)

        let pipeline = ImageFiles.Pipeline(diskFolder: diskRoot, maxConcurrentLoads: 4)
        let remoteURL = try XCTUnwrap(URL(string: "https://i.ytimg.com/vi/test123/hqdefault.jpg"))
        let targetSize = CGSize(width: 256, height: 256)

        let fetcher = ImageFetcher(session: session)
        let first = await pipeline.picture(at: remoteURL, covering: targetSize, fetcher: fetcher)
        XCTAssertNotNil(first)
        XCTAssertEqual(StubImageURLProtocol.totalRequests, 1)
        XCTAssertTrue(pipeline.hasDiskCache(for: remoteURL, covering: targetSize))

        let coldPipeline = ImageFiles.Pipeline(diskFolder: diskRoot, maxConcurrentLoads: 4)
        let second = await coldPipeline.picture(at: remoteURL, covering: targetSize, fetcher: fetcher)
        XCTAssertNotNil(second)
        XCTAssertEqual(StubImageURLProtocol.totalRequests, 1)
    }

    func testCachedPictureReturnsLatestImageBeforeSizeIsMeasuredAndInvalidatesPerURL() async throws {
        let diskRoot = makeTempFolder()
        let firstURL = diskRoot.appending(path: "first.png")
        let secondURL = diskRoot.appending(path: "second.png")
        let firstImage = try makeTestImage(width: 40, height: 40)
        let secondImage = try makeTestImage(width: 60, height: 60)
        let pipeline = ImageFiles.Pipeline(diskFolder: diskRoot, maxConcurrentLoads: 4) { url, _ in
            if url == firstURL {
                return (firstImage, true)
            }
            return (secondImage, true)
        }
        let targetSize = CGSize(width: 128, height: 128)

        _ = await pipeline.picture(at: firstURL, covering: targetSize)
        _ = await pipeline.picture(at: secondURL, covering: targetSize)

        XCTAssertNotNil(pipeline.cachedPicture(at: firstURL, covering: nil))
        XCTAssertNotNil(pipeline.cachedPicture(at: secondURL, covering: nil))
        XCTAssertTrue(pipeline.hasDiskCache(for: firstURL, covering: targetSize))
        XCTAssertTrue(pipeline.hasDiskCache(for: secondURL, covering: targetSize))

        pipeline.invalidate(url: firstURL)

        XCTAssertNil(pipeline.cachedPicture(at: firstURL, covering: nil))
        XCTAssertNil(pipeline.cachedPicture(at: firstURL, covering: targetSize))
        XCTAssertFalse(pipeline.hasDiskCache(for: firstURL, covering: targetSize))
        XCTAssertNotNil(pipeline.cachedPicture(at: secondURL, covering: nil))
        XCTAssertTrue(pipeline.hasDiskCache(for: secondURL, covering: targetSize))
    }

    func testDecodedAndDiskLoadedJPEGsMaterializeIntoNativeBGRA() async throws {
        let diskRoot = makeTempFolder()
        let photoURL = try writeJPEG(width: 400, height: 300)
        let targetSize = CGSize(width: 256, height: 256)

        let firstPipeline = ImageFiles.Pipeline(diskFolder: diskRoot, maxConcurrentLoads: 4)
        let firstAssetValue = await firstPipeline.asset(at: photoURL, covering: targetSize)
        let firstAsset = try XCTUnwrap(firstAssetValue)
        let firstCG = try XCTUnwrap(firstAsset.image.cgImage)
        XCTAssertEqual(firstCG.bitsPerPixel, 32)
        XCTAssertEqual(firstCG.alphaInfo, .noneSkipFirst)
        XCTAssertEqual(firstCG.bitmapInfo.intersection(.byteOrderMask), .byteOrder32Little)
        XCTAssertTrue(firstPipeline.hasDiskCache(for: photoURL, covering: targetSize))

        let coldPipeline = ImageFiles.Pipeline(diskFolder: diskRoot, maxConcurrentLoads: 4)
        let diskAssetValue = await coldPipeline.asset(at: photoURL, covering: targetSize)
        let diskAsset = try XCTUnwrap(diskAssetValue)
        let diskCG = try XCTUnwrap(diskAsset.image.cgImage)
        XCTAssertEqual(diskCG.bitsPerPixel, 32)
        XCTAssertEqual(diskCG.alphaInfo, .noneSkipFirst)
        XCTAssertEqual(diskCG.bitmapInfo.intersection(.byteOrderMask), .byteOrder32Little)
    }

    private func writeJPEG(width: Int, height: Int) throws -> URL {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ))
        context.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.85, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let url = FileManager.default.temporaryDirectory.appending(path: "photo-\(UUID().uuidString).jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    private func makeTempFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "img-test-\(UUID().uuidString)")
        addTeardownBlock {
            try? FileManager.default.removeItem(at: folder)
        }
        return folder
    }

    private func makeTestImage(width: Int, height: Int) throws -> UIImage {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try XCTUnwrap(context.makeImage())
        return UIImage(cgImage: cgImage)
    }

    private func writePhoto(width: Int, height: Int, orientation: UInt32) throws -> URL {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let url = FileManager.default.temporaryDirectory.appending(path: "photo-\(UUID().uuidString).png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }
}

import XCTest
@testable import REED

final class WebPageIdentityTests: XCTestCase {
    func testEveryCropMessageReportsItsGeneration() {
        let script = LiveCropWebView.Coordinator.script(selector: ".figure", generation: 7)
        XCTAssertTrue(script.contains("const generation = 7;"), script)
        XCTAssertTrue(script.contains("height: height, generation: generation"), script)
        XCTAssertTrue(script.contains("kind: \"missing\", generation: generation"), script)
    }

    func testThePlayerPageReportsItsGeneration() {
        let page = YouTubeEmbedView.page(
            videoID: "abc",
            origin: URL(string: "https://example.com")!,
            start: 12,
            generation: 3
        )
        XCTAssertTrue(page.contains("payload.generation = 3;"), page)
    }

    func testThePlayerPageStartsAtTheSavedSecond() {
        let page = YouTubeEmbedView.page(
            videoID: "abc",
            origin: URL(string: "https://example.com")!,
            start: 12.7,
            generation: 1
        )
        XCTAssertTrue(page.contains("start=12&"), page)
    }

    func testLiveCropLoadedTargetDistinguishesSelectorsForTheSameURL() throws {
        let page = try XCTUnwrap(URL(string: "https://example.com/article"))
        let first = LiveCropWebView.LoadedTarget(url: page, selector: ".fig-1")
        let second = LiveCropWebView.LoadedTarget(url: page, selector: ".fig-2")
        let same = LiveCropWebView.LoadedTarget(url: page, selector: ".fig-1")
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first, same)
    }

    @MainActor
    func testLiveCropHeightCacheEvictsOldestEntriesBeyondLimit() {
        LiveCropView.clearHeightCache()
        defer { LiveCropView.clearHeightCache() }

        let total = LiveCropView.maxCachedHeights + 15
        for index in 0..<total {
            LiveCropView.cacheHeight(CGFloat(100 + index), for: "key-\(index)")
        }

        XCTAssertNil(LiveCropView.cachedHeight(for: "key-0"))
        XCTAssertNil(LiveCropView.cachedHeight(for: "key-14"))
        XCTAssertEqual(LiveCropView.cachedHeight(for: "key-15"), 115)
        XCTAssertEqual(LiveCropView.cachedHeight(for: "key-\(total - 1)"), CGFloat(100 + total - 1))
    }
}

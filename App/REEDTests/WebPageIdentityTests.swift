import WebKit
import XCTest
@testable import REED

final class WebPageIdentityTests: XCTestCase {
    @MainActor
    func testLocalFigureOpensOfflineAndReportsAMissingSelection() throws {
        try checkFigure(header: "<html>")
        try checkFigure(header: #"<!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">"#)
    }

    @MainActor
    private func checkFigure(header: String) throws {
        let html = """
        \(header)
        <body style="margin:0">
        <svg style="display:block" width="100%" height="145"><circle r="20" cx="50" cy="50"/></svg>
        </body>
        """
        let url = FileManager.default.temporaryDirectory.appending(path: "offline-figure.html")
        try html.write(to: url, atomically: true, encoding: .utf8)
        let browser = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        let coordinator = LiveCropWebView.Coordinator()
        browser.configuration.userContentController.add(coordinator, name: "crop")
        browser.navigationDelegate = coordinator
        defer {
            LiveCropWebView.dismantleUIView(browser, coordinator: coordinator)
        }
        for selector in [nil, "#missing"] {
            let received = expectation(description: selector ?? "local chart")
            received.assertForOverFulfill = false
            let expected: CropPhase = selector == nil ? .shown(145) : .failed("The figure is not on this page.", source: nil)
            coordinator.onPhase = { phase in
                XCTAssertEqual(phase, expected)
                received.fulfill()
            }
            coordinator.start(url, selector: selector, in: browser)
            wait(for: [received], timeout: 5)
            coordinator.onPhase = nil
        }
    }

    @MainActor
    func testFailedFigureOffersOnlyAnOriginalWebPage() throws {
        for address in ["https://distill.pub/2017/momentum/", "http://example.org/chart", "file:///assets/chart.html"] {
            let url = try XCTUnwrap(URL(string: address))
            let target = LiveCropWebView.LoadedTarget(url: url, selector: ".fig-1")
            XCTAssertEqual(target.failure("Offline"), .failed("Offline", source: url.isFileURL ? nil : url))
        }
    }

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
        XCTAssertTrue(page.contains("window.reedPause"), page)
        XCTAssertTrue(page.contains("post({kind:\"playing\"})"), page)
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

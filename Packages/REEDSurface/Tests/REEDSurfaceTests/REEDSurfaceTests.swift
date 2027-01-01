import CardSurface
import PlateViewer
import XCTest

final class REEDSurfaceTests: XCTestCase {
    func testGridLayoutPolicyComputesDeterministicColumnsAndAspect() {
        let policy = GridLayoutPolicy.standard
        let phone = policy.geometry(forContainerWidth: 390)
        let pad = policy.geometry(forContainerWidth: 1024)

        XCTAssertGreaterThanOrEqual(phone.columns, 2)
        XCTAssertGreaterThan(pad.columns, phone.columns)
        XCTAssertEqual(phone.cardHeight, phone.cardWidth / policy.cardAspect, accuracy: 0.001)
        XCTAssertEqual(pad.cardHeight, pad.cardWidth / policy.cardAspect, accuracy: 0.001)
    }

    func testGridPrefetchPlannerPrioritizesRequestedThenAheadThenBehindAndCapsBatch() {
        let policy = GridPrefetchPolicy(aheadCount: 4, behindCount: 2, maxBatchSize: 6)
        let plan = GridPrefetchPlanner.plan(requested: [5, 6, 5], totalCount: 20, policy: policy)

        XCTAssertEqual(plan, [5, 6, 7, 8, 9, 10])
    }

    func testGridPrefetchPlannerClampsToBoundsAndIncludesBehindWhenRoomRemains() {
        let policy = GridPrefetchPolicy(aheadCount: 2, behindCount: 2, maxBatchSize: 10)
        let plan = GridPrefetchPlanner.plan(requested: [18, 19], totalCount: 20, policy: policy)

        XCTAssertEqual(plan, [18, 19, 17, 16])
    }

    @MainActor
    func testGridPrefetchDriverCancelsPreviousBatchAndCapsToPolicyMax() async {
        let driver = GridPrefetchDriver<Int>(policy: GridPrefetchPolicy(maxBatchSize: 3))
        var completedBatches: [[Int]] = []

        driver.schedule(items: [1, 2, 3, 4, 5]) { batch in
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else {
                return
            }
            completedBatches.append(batch)
        }
        driver.schedule(items: [10, 11, 12, 13]) { batch in
            completedBatches.append(batch)
        }

        try? await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(completedBatches, [[10, 11, 12]])
    }

    func testDisplayTitleInsertsZeroWidthBreaksInDomains() {
        let broken = DisplayTitle.breakable("Read arxiv.org/abs/2501")
        XCTAssertTrue(broken.contains("\u{200B}"))
        XCTAssertEqual(DisplayTitle.breakable("Plain title"), "Plain title")
    }

    func testScrollViewBottomOverscrollClampsAtZeroAndMeasuresPull() {
        XCTAssertEqual(
            scrollViewBottomOverscroll(
                contentOffsetY: 100,
                contentHeight: 1000,
                boundsHeight: 600,
                topInset: 0,
                bottomInset: 0
            ),
            0
        )
        XCTAssertEqual(
            scrollViewBottomOverscroll(
                contentOffsetY: 445,
                contentHeight: 1000,
                boundsHeight: 600,
                topInset: 0,
                bottomInset: 0
            ),
            45
        )
    }
}

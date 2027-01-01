import CorePrimitives
import XCTest

final class CorePrimitivesTests: XCTestCase {
    func testEpochFenceIssuesMonotonicTokensAndDropsStaleOnes() {
        var fence = EpochFence()
        let first = fence.next()
        XCTAssertEqual(first, 1)
        XCTAssertTrue(fence.accepts(first))

        let second = fence.next()
        XCTAssertEqual(second, 2)
        XCTAssertTrue(fence.accepts(second))
        XCTAssertFalse(fence.accepts(first))
        XCTAssertFalse(fence.accepts(nil))

        fence.invalidate()
        XCTAssertFalse(fence.accepts(second))
    }

    func testEpochFenceAdoptTracksExternalRequestID() {
        var fence = EpochFence()
        fence.adopt(42)
        XCTAssertTrue(fence.accepts(42))
        XCTAssertFalse(fence.accepts(41))
        fence.invalidate()
        XCTAssertFalse(fence.accepts(42))
    }

    @MainActor
    func testSerialPassCoalescesConcurrentRequestsWithoutDroppingLatest() async {
        let pass = SerialPass()
        var ran: [Int] = []

        let first = Task {
            await pass.run {
                ran.append(1)
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        try? await Task.sleep(for: .milliseconds(5))
        let second = Task {
            await pass.run {
                ran.append(2)
            }
        }
        let third = Task {
            await pass.run {
                ran.append(3)
            }
        }

        await first.value
        await second.value
        await third.value

        XCTAssertEqual(ran, [1, 3])
        XCTAssertFalse(pass.isRunning)
    }

    func testSingleFlightDeduplicatesConcurrentWorkForSameKey() async throws {
        let flight = SingleFlight<String, Int>()
        let counter = CallCounter()

        async let first = flight.run(key: "cover-1") {
            let value = await counter.increment()
            try? await Task.sleep(for: .milliseconds(25))
            return value
        }
        async let second = flight.run(key: "cover-1") {
            let value = await counter.increment()
            return value
        }

        let results = try await [first, second]
        XCTAssertEqual(results, [1, 1])
        let totalCalls = await counter.count
        XCTAssertEqual(totalCalls, 1)
    }

    func testTimelineSyncFindsActiveSegmentByBinarySearch() {
        let segments = [
            TimedSegment(id: "a", index: 0, startSeconds: 0),
            TimedSegment(id: "b", index: 1, startSeconds: 12.5),
            TimedSegment(id: "c", index: 2, startSeconds: 30.0),
            TimedSegment(id: "d", index: 3, startSeconds: 60.0),
        ]

        XCTAssertEqual(TimelineSync.activeIndex(in: segments, at: -1), 0)
        XCTAssertEqual(TimelineSync.activeIndex(in: segments, at: 0), 0)
        XCTAssertEqual(TimelineSync.activeIndex(in: segments, at: 12.4), 0)
        XCTAssertEqual(TimelineSync.activeIndex(in: segments, at: 12.5), 1)
        XCTAssertEqual(TimelineSync.activeIndex(in: segments, at: 45.0), 2)
        XCTAssertEqual(TimelineSync.activeIndex(in: segments, at: 120.0), 3)
        XCTAssertEqual(TimelineSync.activeIndex(in: [], at: 5.0), 0)
    }

    @MainActor
    func testLatestTaskCancelsPriorWorkAndRunsLatest() async {
        let latest = LatestTask()
        var completed: [Int] = []

        latest.schedule(after: .milliseconds(80)) {
            completed.append(1)
        }
        latest.schedule(after: .milliseconds(15)) {
            completed.append(2)
        }

        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(completed, [2])
        latest.cancel()
        XCTAssertFalse(latest.isRunning)
    }
}

private actor CallCounter {
    private(set) var count = 0

    func increment() -> Int {
        count += 1
        return count
    }
}

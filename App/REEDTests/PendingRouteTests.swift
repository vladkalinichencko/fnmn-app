import XCTest
@testable import REED

final class PendingRouteTests: XCTestCase {
    func testALibraryThatIsNotReadyKeepsTheRouteWaiting() {
        let (rest, route) = PendingRoute.continueReading.consume(.needsFolder) {
            .item("one")
        }
        XCTAssertEqual(rest, .continueReading)
        XCTAssertNil(route)
    }

    func testAReadyLibraryTakesTheRouteAndClearsIt() {
        let (rest, route) = PendingRoute.continueReading.consume(.ready) {
            .item("one")
        }
        XCTAssertEqual(rest, .none)
        XCTAssertEqual(route, .item("one"))
    }

    func testTheRouteIsAskedForOnlyOnce() {
        let (rest, _) = PendingRoute.continueReading.consume(.ready) {
            .item("one")
        }
        let second = rest.consume(.ready) {
            XCTFail("nothing is left to open")
            return .item("two")
        }
        XCTAssertEqual(second.0, .none)
        XCTAssertNil(second.1)
    }

    func testNothingToContinueStillClearsTheWait() {
        let (rest, route) = PendingRoute.continueReading.consume(.ready) {
            nil
        }
        XCTAssertEqual(rest, .none)
        XCTAssertNil(route)
    }

    @MainActor
    func testExplicitDeepLinkTakesPriorityOverPendingContinueOnReady() {
        let navigation = WindowNavigation()
        navigation.enqueueContinue(phase: .loading) {
            .item("continued")
        }
        navigation.enqueue(.item("explicit", piece: 4, seconds: nil), phase: .loading)

        navigation.resolvePending(phase: .ready) {
            .item("continued")
        }

        XCTAssertEqual(navigation.tab, .library)
        XCTAssertEqual(navigation.library, [.item("explicit", piece: 4, seconds: nil)])
        XCTAssertEqual(navigation.pending, .none)
        XCTAssertTrue(navigation.pendingItems.isEmpty)
    }

    @MainActor
    func testPendingContinueOpensWhenNoDeepLinkQueued() {
        let navigation = WindowNavigation()
        navigation.enqueueContinue(phase: .loading) {
            .item("continued")
        }

        navigation.resolvePending(phase: .ready) {
            .item("continued")
        }

        XCTAssertEqual(navigation.library, [.item("continued")])
        XCTAssertEqual(navigation.pending, .none)
    }
}

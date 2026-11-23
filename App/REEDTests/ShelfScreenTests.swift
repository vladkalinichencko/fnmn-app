import XCTest
@testable import REED

final class ShelfScreenTests: XCTestCase {
    func testTheShelfWaitsForTheLibraryBeforeClaimingItIsEmpty() {
        XCTAssertEqual(ShelfScreen.phase(hasContent: true, settling: true, waiting: 0), .content)
        XCTAssertEqual(ShelfScreen.phase(hasContent: false, settling: true, waiting: 0), .settling)
        XCTAssertEqual(ShelfScreen.phase(hasContent: false, settling: false, waiting: 0), .empty)
        XCTAssertEqual(ShelfScreen.phase(hasContent: true, settling: false, waiting: 0), .content)
    }

    func testTheShelfSaysItWaitsForICloudInsteadOfClaimingItIsEmpty() {
        XCTAssertEqual(ShelfScreen.phase(hasContent: false, settling: false, waiting: 3), .waiting(3))
        XCTAssertEqual(ShelfScreen.phase(hasContent: true, settling: false, waiting: 3), .content)
        XCTAssertEqual(ShelfScreen.phase(hasContent: false, settling: true, waiting: 3), .settling)
    }
}

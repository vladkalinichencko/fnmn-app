import XCTest
@testable import REED

final class LibraryDialogsTests: XCTestCase {
    func testANewCollectionStartsEmptyAndKeepsWhatIsTyped() {
        let dialog = dialogReduce(.none, .nameAlbum(adding: nil))
        XCTAssertEqual(dialog, .namingAlbum(adding: nil, draft: ""))

        let typed = dialogReduce(dialog, .typeAlbumName("Science"))
        XCTAssertEqual(typed, .namingAlbum(adding: nil, draft: "Science"))

        XCTAssertEqual(dialogReduce(typed, .dismiss), .none)
    }

    func testRenamingKeepsTheOldNameAndTheTypedOneApart() {
        let dialog = dialogReduce(.none, .renameAlbum("Old"))
        XCTAssertEqual(dialog, .renamingAlbum(name: "Old", draft: "Old"))
        XCTAssertEqual(dialogReduce(dialog, .typeAlbumName("New")), .renamingAlbum(name: "Old", draft: "New"))
    }

    func testTypingOutsideAnAlbumDialogChangesNothing() {
        XCTAssertEqual(dialogReduce(.none, .typeAlbumName("X")), .none)
        XCTAssertEqual(dialogReduce(.pickingFile, .typeAlbumName("X")), .pickingFile)
    }

    func testBatchActionsCarryEverySelectedItem() {
        XCTAssertEqual(
            dialogReduce(.none, .pickAlbum(itemIDs: ["a", "b"])),
            .pickingAlbum(itemIDs: ["a", "b"])
        )
        XCTAssertEqual(
            dialogReduce(.none, .confirmDelete(itemIDs: ["a", "b"])),
            .confirmingDelete(itemIDs: ["a", "b"])
        )
        XCTAssertEqual(
            dialogReduce(.none, .nameAlbum(adding: ["a", "b"])),
            .namingAlbum(adding: ["a", "b"], draft: "")
        )
    }
}

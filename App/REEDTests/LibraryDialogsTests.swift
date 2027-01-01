import CardSurface
import REEDCore
import SwiftUI
import UIKit
import XCTest
import REEDDesignSystem
@testable import REED

final class LibraryDialogsTests: XCTestCase {
    @MainActor
    func testSearchCoversTheUnderlyingLibraryInEveryPhase() {
        for width in [320.0, 920.0] {
            for searching in [true, false] {
                for empty in [true, false] {
                    let screen = SearchResultsList(query: "query", searching: searching, empty: empty) {
                        if !empty {
                            Text("Hit")
                        }
                    }
                    let host = UIHostingController(rootView: screen)
                    let measured = host.sizeThatFits(in: CGSize(width: width, height: 480))
                    XCTAssertEqual(measured.width, width, accuracy: 1, "searching=\(searching) empty=\(empty)")
                }
            }
        }
    }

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

    func testRemovalFollowsTheCurrentConfirmationAndDismissalClearsIt() {
        let id = UUID()
        let annotation = dialogReduce(.none, .confirmAnnotationDelete(id))
        XCTAssertEqual(annotation.removal?.change, .removeAnnotation(id))
        XCTAssertNil(dialogReduce(annotation, .dismiss).removal)
        let collection = dialogReduce(annotation, .confirmAlbumDelete("Reading"))
        XCTAssertEqual(collection.removal?.change, .deleteCollection("Reading"))
        XCTAssertNil(dialogReduce(collection, .dismiss).removal)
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

    func testRenamingAMaterialKeepsItsIDAndDraftAndIgnoresOtherDialogs() {
        let dialog = dialogReduce(.none, .renameMaterial(itemID: "item:1", title: "Old Title"))
        XCTAssertEqual(dialog, .renamingMaterial(itemID: "item:1", title: "Old Title", draft: "Old Title"))

        let typed = dialogReduce(dialog, .typeMaterialTitle("New Title"))
        XCTAssertEqual(typed, .renamingMaterial(itemID: "item:1", title: "Old Title", draft: "New Title"))

        XCTAssertEqual(dialogReduce(.none, .typeMaterialTitle("X")), .none)
        XCTAssertEqual(dialogReduce(.renamingAlbum(name: "A", draft: "A"), .typeMaterialTitle("X")), .renamingAlbum(name: "A", draft: "A"))
        XCTAssertEqual(dialogReduce(typed, .dismiss), .none)
    }

    @MainActor
    func testSettingsToolbarButtonMatchesAddMenuBarItem() throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let rootView = TabView {
            Tab("Library", systemImage: "books.vertical") {
                NavigationStack {
                    Color.clear
                        .navigationTitle("Library")
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                SettingsToolbarButton {}
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Menu {
                                    Button("Link") {}
                                } label: {
                                    Label("Add", systemImage: "plus")
                                        .foregroundStyle(.primary)
                                }
                            }
                        }
                }
            }
        }
        .tint(REEDColor.accent)

        let host = UIHostingController(rootView: rootView)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        func findNavigationController(in controller: UIViewController) -> UINavigationController? {
            if let navigation = controller as? UINavigationController {
                return navigation
            }
            for child in controller.children {
                if let navigation = findNavigationController(in: child) {
                    return navigation
                }
            }
            return nil
        }

        let navigation = try XCTUnwrap(findNavigationController(in: host))
        let navigationItem = try XCTUnwrap(navigation.topViewController?.navigationItem)
        let leadingItems = (navigationItem.leftBarButtonItems ?? [])
            + navigationItem.leadingItemGroups.flatMap(\.barButtonItems)
        let trailingItems = (navigationItem.rightBarButtonItems ?? [])
            + navigationItem.trailingItemGroups.flatMap(\.barButtonItems)

        let settingsItem = try XCTUnwrap(leadingItems.first { $0.title == "Settings" })
        let addItem = try XCTUnwrap(trailingItems.first { $0.title == "Add" })

        XCTAssertEqual(settingsItem.style, addItem.style)
        XCTAssertNil(settingsItem.tintColor)
        XCTAssertEqual(settingsItem.hidesSharedBackground, addItem.hidesSharedBackground)
        XCTAssertEqual(settingsItem.sharesBackground, addItem.sharesBackground)
    }
}

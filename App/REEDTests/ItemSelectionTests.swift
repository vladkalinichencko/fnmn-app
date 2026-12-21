import REEDCore
import XCTest
@testable import REED

@MainActor
final class ItemSelectionTests: XCTestCase {
    func testSelectionStartsOnlyWhenAskedAndToggleFillsIt() {
        let selection = ItemSelection()
        XCTAssertFalse(selection.isSelecting)
        selection.toggle("a")
        XCTAssertFalse(selection.isSelecting)
        XCTAssertTrue(selection.ids.isEmpty)

        selection.toggleFromMenu("a")
        XCTAssertTrue(selection.isSelecting)
        XCTAssertEqual(selection.ids, ["a"])

        selection.end()
        XCTAssertFalse(selection.isSelecting)
        XCTAssertTrue(selection.ids.isEmpty)
    }

    func testTheContextMenuStartsWithTheChosenItemAndCanAddAnother() {
        let selection = ItemSelection()

        selection.toggleFromMenu("a")
        XCTAssertTrue(selection.isSelecting)
        XCTAssertEqual(selection.ids, ["a"])

        selection.toggleFromMenu("b")
        XCTAssertEqual(selection.ids, ["a", "b"])
        selection.toggleFromMenu("a")
        XCTAssertEqual(selection.ids, ["b"])
    }

    func testASingleUnreadArticleOffersReadArchiveAndItself() {
        let item = items(.article, .article)[0]
        let plan = itemMenuPlan(items: [item]) { _ in ItemMenuFacts() }

        XCTAssertEqual(plan.readable, [item])
        XCTAssertTrue(plan.markRead)
        XCTAssertTrue(plan.archive)
        XCTAssertEqual(plan.single, item)
        XCTAssertTrue(plan.formattable.isEmpty)
        XCTAssertTrue(plan.started.isEmpty)
        XCTAssertTrue(plan.removable.isEmpty)
        XCTAssertTrue(plan.jobs.isEmpty)
    }

    func testAMixedReadSelectionMarksAllRead() {
        let items = items(.article, .article)
        var read = ReadingProgress()
        read = read.applying(.setRead(true, itemID: items[0].id))
        let plan = itemMenuPlan(items: items) { item in
            ItemMenuFacts(status: read.status(of: item.id))
        }

        XCTAssertEqual(plan.readable, items)
        XCTAssertTrue(plan.markRead)
    }

    func testASelectionOfReadItemsOffersUnread() {
        let items = items(.article, .article)
        let plan = itemMenuPlan(items: items) { _ in ItemMenuFacts(status: .read) }

        XCTAssertFalse(plan.markRead)
    }

    func testLinksStayOutOfReadMarkingButKeepFormatAgain() throws {
        let items = items(.article, .link, .video)
        let link = try XCTUnwrap(items.first { $0.kind == .link })
        let plan = itemMenuPlan(items: items) { item in
            ItemMenuFacts(hasOriginal: item.id == link.id, status: .unread)
        }

        XCTAssertEqual(plan.readable.map(\.kind), [.article, .video])
        XCTAssertEqual(plan.formattable, [link])
        XCTAssertNil(plan.single)
    }

    func testMenuReadsEachSelectedItemOnce() {
        let selected = items(.article, .link, .video)
        var reads: [String] = []
        _ = itemMenuPlan(items: selected) { item in
            reads.append(item.id)
            return ItemMenuFacts()
        }
        XCTAssertEqual(reads, selected.map(\.id))
    }

    func testAJobbedLinkLosesFormatAgainToItsJob() {
        let items = items(.link)
        let job = ImportJob(id: UUID(), input: .link(URL(string: "https://example.com/x")!), phase: .failed("no", on: .tile))
        let plan = itemMenuPlan(items: items) { _ in ItemMenuFacts(job: job, hasOriginal: true) }

        XCTAssertEqual(plan.jobs, [job])
        XCTAssertTrue(plan.formattable.isEmpty)
    }

    func testStartedItemsAloneOfferRemoveFromContinue() {
        let items = items(.article, .article)
        let plan = itemMenuPlan(items: items) { item in
            ItemMenuFacts(status: item.id == items[0].id ? .started : .unread)
        }

        XCTAssertEqual(plan.started, [items[0]])
    }

    func testMixedArchiveStatesOfferArchiveAndAllArchivedOffersUnarchive() {
        let items = items(.article, .article)
        let mixed = itemMenuPlan(items: items) { item in
            ItemMenuFacts(archived: item.id == items[0].id)
        }
        XCTAssertTrue(mixed.archive)

        let all = itemMenuPlan(items: items) { _ in ItemMenuFacts(archived: true) }
        XCTAssertFalse(all.archive)
    }

    func testOnlyAlbumMembersAreOfferedRemoval() {
        let items = items(.article, .article, .article)
        let plan = itemMenuPlan(items: items) { item in
            ItemMenuFacts(removable: item.id != items[2].id)
        }

        XCTAssertEqual(plan.removable, [items[0], items[1]])
    }

    private func items(_ kinds: Material.Kind...) -> [MenuEntry] {
        kinds.enumerated().map { index, kind in
            MenuEntry(id: "item-\(index)", kind: kind.itemKind, originalURL: URL(string: "https://example.com/\(index)")!)
        }
    }
}

private extension Material.Kind {
    var itemKind: REEDCore.LibraryItem.Kind {
        switch self {
        case .article: .article
        case .video: .video
        case .book: .book
        case .link: .link
        case .hub: .hub
        }
    }
}

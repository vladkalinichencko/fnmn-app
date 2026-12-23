@testable import REEDCore
import Foundation
import Testing

private func package(
    id: String,
    folders: [String] = [],
    source: URL? = nil,
    kind: Material.Kind = .article
) -> ImportPackage {
    ImportPackage(
        material: Material(
            id: id,
            kind: kind,
            title: id,
            sourceURL: source ?? URL(string: "https://example.com/\(id)")!
        ),
        sections: [],
        blocks: [],
        folders: folders,
        body: "Body text for \(id)."
    )
}

private func libraryEvent(_ seconds: TimeInterval, _ change: LibraryChange) -> JournalEvent {
    JournalEvent(time: Date(timeIntervalSinceReferenceDate: seconds), change: .library(change))
}

private func mergeLibrary(_ events: [JournalEvent], into snapshot: LibrarySnapshot) -> LibrarySnapshot {
    merge(events, into: snapshot, ReadingProgress(), sync: JournalKnowledge()).catalog
}

@Test func explicitClearsReachAnotherDeviceWithoutClearingUnrelatedFields() throws {
    let id = "book"
    var snapshot = LibrarySnapshot()
    try snapshot.importPackage(package(id: id), at: .distantPast)
    snapshot = try snapshot.applying(.renameMaterial(itemID: id, title: "Mine"))
    var progress = ReadingProgress()
    progress.folded[id] = [1]
    progress.lines[id] = ReadingLine(piece: 3, fraction: 0.5)
    progress.readThrough[id] = 2
    progress.readings[id] = MaterialReading(isRead: true, progress: 0.8)
    let cleared = PerArticleState(
        itemID: id,
        isReadUpdatedAt: .now,
        foldedUpdatedAt: .now,
        readingLineUpdatedAt: .now,
        customTitleUpdatedAt: .now
    )
    let result = PerArticleStateMigration.apply(
        states: [id: cleared], collections: CollectionsIndex(), to: snapshot, progress: progress
    )
    #expect(result.snapshot.titles[id] == nil)
    #expect(result.snapshot.articles.first?.material.title == id)
    #expect(result.progress.folded[id] == nil)
    #expect(result.progress.lines[id] == nil)
    #expect(result.progress.readings[id]?.isRead == false)
    #expect(result.progress.readThrough[id] == 2)
    #expect(result.progress.readings[id]?.progress == 0.8)
}

@Test func deletionSurvivesOfflineEditsButNotAnIntentionalReimport() throws {
    let id = "article:removed"
    let created = Date(timeIntervalSince1970: 100)
    let deleted = Date(timeIntervalSince1970: 200)
    let restored = Date(timeIntervalSince1970: 300)
    var snapshot = LibrarySnapshot()
    try snapshot.importPackage(package(id: id), at: created)
    let old = PerArticleState(itemID: id, isRead: true, isReadUpdatedAt: restored, addedAt: created)
    let tombstone = PerArticleState(itemID: id, deletedAt: deleted)
    #expect(PerArticleState.merged(old, with: tombstone) == tombstone)
    #expect(PerArticleState.merged(tombstone, with: old) == tombstone)
    let removed = PerArticleStateMigration.apply(
        states: [id: tombstone], collections: CollectionsIndex(), to: snapshot,
        progress: ReadingProgress().applying(.setRead(true, itemID: id))
    )
    #expect(removed.snapshot.articles.isEmpty)
    #expect(removed.snapshot.deletedAt[id] == deleted)
    #expect(removed.progress.readings[id] == nil)
    var reimported = removed.snapshot
    try reimported.importPackage(package(id: id), at: restored)
    let next = PerArticleStateMigration.apply(
        states: [id: tombstone], collections: CollectionsIndex(), to: reimported, progress: removed.progress
    )
    #expect(next.snapshot == reimported)
    let fresh = PerArticleState.merged(tombstone, with: PerArticleState(itemID: id, addedAt: restored))
    #expect(PerArticleState.merged(fresh, with: old) == fresh)
}

@Test func aFirstDeliveryLearnsItsFolders() throws {
    var library = LibrarySnapshot()
    try library.importPackage(package(id: "article:new", folders: ["Suggested"]), at: .now)
    #expect(library.albums(of: "article:new") == ["Suggested"])
}

@Test func aPlacementRecordedBeforeItsDeliveryKeepsTheDefaultFoldersOut() throws {
    let id = "article:late"
    var library = mergeLibrary([libraryEvent(1, .addToCollection("Rendering", itemIDs: [id]))], into: LibrarySnapshot())
    #expect(library.articles.isEmpty)
    try library.importPackage(package(id: id, folders: ["Suggested"]), at: .now)
    #expect(library.albums(of: id) == ["Rendering"])
}

@Test func anItemTakenOutOfEveryAlbumStaysOutWhenTheDeliveryComesAgain() throws {
    let id = "article:a"
    var library = LibrarySnapshot()
    try library.importPackage(package(id: id, folders: ["Suggested"]), at: .now)
    library = try library.applying(.removeFromCollection("Suggested", itemID: id))
    #expect(library.placements[id]?.isEmpty == true)
    try library.importPackage(package(id: id, folders: ["Suggested"]), at: .now)
    #expect(library.albums(of: id).isEmpty)
}

@Test func deletingAnItemForgetsItsPlacementDecision() throws {
    let id = "article:d"
    var library = LibrarySnapshot()
    try library.importPackage(package(id: id, folders: ["Suggested"]), at: .now)
    library = try library.applying(.removeFromCollection("Suggested", itemID: id))
    library = try library.applying(.delete(itemID: id))
    try library.importPackage(package(id: id, folders: ["Suggested"]), at: .now)
    #expect(library.albums(of: id) == ["Suggested"])
}

@Test func anItemWhoseOnlyAlbumWasDeletedStaysUnsortedOnReimport() throws {
    let id = "article:e"
    var library = LibrarySnapshot()
    try library.importPackage(package(id: id, folders: ["Suggested"]), at: .now)
    library = try library.applying(.deleteCollection("Suggested"))
    #expect(library.placements[id]?.isEmpty == true)
    try library.importPackage(package(id: id, folders: ["Suggested"]), at: .now)
    #expect(library.albums(of: id).isEmpty)
}

@Test func aLinkStubHandsItsAlbumToTheRealArticle() throws {
    let url = try #require(URL(string: "https://example.com/story"))
    var library = LibrarySnapshot()
    try library.importPackage(.link(url), at: .now)
    let linkID = "link:\(url.absoluteString)"
    library = try library.applying(.addToCollection("Reading", itemIDs: [linkID]))
    try library.importPackage(package(id: "article:real", folders: ["Suggested"], source: url), at: .now)
    #expect(library.albums(of: "article:real") == ["Reading"])
    #expect(library.articles.count == 1)
}

@Test func aLinkStubHandsItsUnsortedDecisionToTheRealArticle() throws {
    let url = try #require(URL(string: "https://example.com/quiet"))
    var library = LibrarySnapshot()
    try library.importPackage(.link(url), at: .now)
    let linkID = "link:\(url.absoluteString)"
    library = try library.applying(.addToCollection("Reading", itemIDs: [linkID]))
    library = try library.applying(.removeFromCollection("Reading", itemID: linkID))
    try library.importPackage(package(id: "article:real2", folders: ["Suggested"], source: url), at: .now)
    #expect(library.albums(of: "article:real2").isEmpty)
    #expect(library.articles.count == 1)
}

@Test func anAlbumCreatedOnTwoDevicesIsOneAlbum() throws {
    let first = mergeLibrary([libraryEvent(1, .createCollection("Theory"))], into: LibrarySnapshot())
    #expect(first.albums == ["Theory"])
    let second = mergeLibrary([libraryEvent(2, .createCollection("Theory"))], into: first)
    #expect(second.albums == ["Theory"])
}

@Test func aRenameOntoAnExistingAlbumKeepsTheSourceName() throws {
    var library = LibrarySnapshot()
    library.albums = ["Old", "Taken"]
    library.placements["article:x"] = ["Old"]
    let merged = mergeLibrary([libraryEvent(1, .renameCollection("Old", to: "Taken"))], into: library)
    #expect(merged.albums == ["Old", "Taken"])
    #expect(merged.albums(of: "article:x") == ["Old"])
}

@Test func aRenameToAFreshNameMovesTheAlbumsAndPlacements() throws {
    var library = LibrarySnapshot()
    library.albums = ["Old"]
    library.placements["article:x"] = ["Old"]
    let merged = mergeLibrary([libraryEvent(1, .renameCollection("Old", to: "New"))], into: library)
    #expect(merged.albums == ["New"])
    #expect(merged.albums(of: "article:x") == ["New"])
}

@Test func twoDevicesConvergeOnTheSamePlacementsRegardlessOfOrder() throws {
    let id = "article:both"
    let unsort = libraryEvent(10, .removeFromCollection("Suggested", itemID: id))
    let place = libraryEvent(5, .addToCollection("Reading", itemIDs: [id]))
    let forward = mergeLibrary([place, unsort], into: LibrarySnapshot())
    let backward = mergeLibrary([unsort, place], into: LibrarySnapshot())
    #expect(forward.placements == backward.placements)
    #expect(forward.placements[id] == ["Reading"])
}

@Test func aMaterialRenameConvergesAcrossOrderGhostDeliveryAndLinkReplacement() throws {
    let url = try #require(URL(string: "https://example.com/renamed-post"))
    let id = "article:renamed"
    let earlier = libraryEvent(5, .renameMaterial(itemID: id, title: "Early"))
    let later = libraryEvent(10, .renameMaterial(itemID: id, title: "Final"))
    var forward = mergeLibrary([earlier, later], into: LibrarySnapshot())
    var backward = mergeLibrary([later, earlier], into: LibrarySnapshot())
    #expect(forward.titles[id] == "Final")
    #expect(backward.titles[id] == "Final")

    try forward.importPackage(package(id: id, folders: [], source: url), at: .now)
    try backward.importPackage(package(id: id, folders: [], source: url), at: .now)
    #expect(forward.articles.first?.material.title == "Final")
    #expect(backward.articles.first?.material.title == "Final")

    var linkFlow = LibrarySnapshot()
    try linkFlow.importPackage(.link(url), at: .now)
    let linkID = "link:\(url.absoluteString)"
    linkFlow = try linkFlow.applying(.renameMaterial(itemID: linkID, title: "Handcrafted"))
    try linkFlow.importPackage(package(id: id, folders: [], source: url), at: .now)
    #expect(linkFlow.articles.first?.material.title == "Handcrafted")
    #expect(linkFlow.titles[linkID] == nil)
}

@Test func staleRemoteStateDoesNotOverwriteNewerLocalProgress() throws {
    let itemID = "article:webxtract"
    let older = Date(timeIntervalSinceReferenceDate: 1000)
    let newer = Date(timeIntervalSinceReferenceDate: 5000)

    var localProgress = ReadingProgress()
    localProgress.readings[itemID] = MaterialReading(openedAt: newer, isRead: false, progress: 0.40)
    localProgress.positions[itemID] = ReadingPosition(blockID: "piece:30", textOffset: 0)
    localProgress.lines[itemID] = ReadingLine(piece: 31, fraction: 0)

    let staleRemote = PerArticleState(
        itemID: itemID,
        position: ReadingPosition(blockID: "piece:1", textOffset: 0),
        positionUpdatedAt: older,
        progress: 0.025,
        lastOpened: older,
        lastOpenedUpdatedAt: older
    )

    let applied = PerArticleStateMigration.apply(
        states: [itemID: staleRemote],
        collections: CollectionsIndex(),
        to: LibrarySnapshot(),
        progress: localProgress
    )

    #expect(applied.progress.readings[itemID]?.progress == 0.40)
    #expect(applied.progress.positions[itemID]?.pieceIndex == 30)
    #expect(applied.progress.lines[itemID] == ReadingLine(piece: 31, fraction: 0))
    #expect(applied.progress.readings[itemID]?.openedAt == newer)
}

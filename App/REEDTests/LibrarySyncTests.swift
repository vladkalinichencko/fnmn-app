import CryptoKit
import REEDCore
import XCTest
@testable import REED

@MainActor
final class LibrarySyncTests: XCTestCase {
    func testTheMachineWalksFlushArticleStatesCatalogDeliveries() {
        var state = librarySyncReduce(.idle, .begin)
        XCTAssertEqual(state, .syncing(step: .flush, pending: 0))
        state = librarySyncReduce(state, .stageSucceeded(pending: 0))
        XCTAssertEqual(state, .syncing(step: .articleStates, pending: 0))
        state = librarySyncReduce(state, .stageSucceeded(pending: 2))
        XCTAssertEqual(state, .syncing(step: .catalog, pending: 2))
        state = librarySyncReduce(state, .stageSucceeded(pending: 0))
        XCTAssertEqual(state, .syncing(step: .deliveries, pending: 2))
        state = librarySyncReduce(state, .stageSucceeded(pending: 3))
        XCTAssertEqual(state, .finished(pending: 5))
    }

    func testAStageFailureStopsTheRunAndBeginStartsItAgain() {
        let failed = librarySyncReduce(.syncing(step: .articleStates, pending: 1), .failed("boom"))
        XCTAssertEqual(failed, .failed("boom"))
        XCTAssertEqual(librarySyncReduce(failed, .begin), .syncing(step: .flush, pending: 0))
        XCTAssertEqual(librarySyncReduce(.finished(pending: 4), .begin), .syncing(step: .flush, pending: 0))
    }

    func testEventsInTheWrongStateChangeNothing() {
        XCTAssertEqual(librarySyncReduce(.idle, .stageSucceeded(pending: 1)), .idle)
        XCTAssertEqual(librarySyncReduce(.finished(pending: 2), .stageSucceeded(pending: 1)), .finished(pending: 2))
        XCTAssertEqual(librarySyncReduce(.failed("x"), .stageSucceeded(pending: 1)), .failed("x"))
    }

    private struct Pair {
        let phone: LibraryModel
        let pad: LibraryModel
        let cloud: URL
        let root: URL
    }

    private func makePair() async throws -> Pair {
        let root = FileManager.default.temporaryDirectory.appending(path: "sync-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud.appending(path: "deliveries"), withIntermediateDirectories: true)
        UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        UserDefaults.standard.set("phone", forKey: "deviceID")
        let phone = LibraryModel(storageURL: root.appending(path: "phone-app"), cacheURL: root.appending(path: "phone-cache"))
        UserDefaults.standard.set("pad", forKey: "deviceID")
        let pad = LibraryModel(storageURL: root.appending(path: "pad-app"), cacheURL: root.appending(path: "pad-cache"))
        await phone.load()
        await pad.load()
        try await phone.linkLibraryFolder(cloud) { _ in }
        try await pad.linkLibraryFolder(cloud) { _ in }
        return Pair(phone: phone, pad: pad, cloud: cloud, root: root)
    }

    private func assertSameLibrary(_ first: LibraryModel, _ second: LibraryModel, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(first.snapshot.albums, second.snapshot.albums, file: file, line: line)
        XCTAssertEqual(first.snapshot.placements, second.snapshot.placements, file: file, line: line)
        XCTAssertEqual(first.progress.readIDs, second.progress.readIDs, file: file, line: line)
        XCTAssertEqual(first.snapshot.deletedAt, second.snapshot.deletedAt, file: file, line: line)
        XCTAssertEqual(Set(first.snapshot.articles.map(\.material.id)), Set(second.snapshot.articles.map(\.material.id)), file: file, line: line)
    }

    func testTwoDevicesReachTheSameLibrary() async throws {
        let pair = try await makePair()
        defer {
            try? FileManager.default.removeItem(at: pair.root)
            UserDefaults.standard.removeObject(forKey: "deviceID")
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }

        let url = try XCTUnwrap(URL(string: "https://example.com/shared-story"))
        try await pair.phone.storePlaceholder(for: .web(url))
        let itemID = try XCTUnwrap(pair.phone.snapshot.articles.first?.material.id)
        await pair.phone.apply(.addToCollection("Reading", itemIDs: [itemID]))
        await pair.phone.saveProgress()

        await pair.pad.syncWithOtherDevices()
        assertSameLibrary(pair.phone, pair.pad)
        XCTAssertEqual(pair.pad.snapshot.albums(of: itemID), ["Reading"])

        await pair.pad.apply(.removeFromCollection("Reading", itemID: itemID))
        await pair.pad.saveProgress()
        await pair.phone.syncWithOtherDevices()
        assertSameLibrary(pair.phone, pair.pad)
        XCTAssertTrue(pair.phone.queries.unsortedItems.contains { $0.id == itemID })
        XCTAssertTrue(pair.pad.queries.unsortedItems.contains { $0.id == itemID })
    }

    func testLinkingFolderAppliesDeletionsBeforeReadingDeliveries() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "link-order-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        let deliveries = cloud.appending(path: "deliveries")
        try FileManager.default.createDirectory(at: deliveries, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }

        let deletedID = "article:gone"
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let deletedAt = Date(timeIntervalSince1970: 1_700_001_000)
        let package = ImportPackage(
            material: Material(
                id: deletedID,
                kind: .article,
                title: "Gone",
                sourceURL: URL(string: "https://example.com/gone")!
            ),
            sections: [],
            blocks: [],
            body: "Old content."
        )
        let archiveURL = deliveries.appending(path: "gone.tar")
        try DeliveryArchive.write(package, files: [], to: archiveURL)
        try FileManager.default.setAttributes([.modificationDate: createdAt], ofItemAtPath: archiveURL.path)

        let store = PerArticleStateStore(cloudRoot: cloud)
        try store.writeState(PerArticleState(itemID: deletedID, deletedAt: deletedAt))

        var reportedSteps: [ImportStep] = []
        let model = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        await model.load()
        try await model.linkLibraryFolder(cloud) { step in
            reportedSteps.append(step)
        }

        XCTAssertTrue(model.snapshot.articles.isEmpty)
        XCTAssertEqual(model.snapshot.deletedAt[deletedID], deletedAt)
        XCTAssertFalse(reportedSteps.contains(where: { $0.fraction != nil }))
    }

    func testAPlacementWaitsForItsDeliveryAndTheDeliveryKeepsIt() async throws {
        let pair = try await makePair()
        defer {
            try? FileManager.default.removeItem(at: pair.root)
            UserDefaults.standard.removeObject(forKey: "deviceID")
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }

        let ghostID = "article:ghost"
        let store = PerArticleStateStore(cloudRoot: pair.cloud)
        try store.writeState(
            PerArticleState(
                itemID: ghostID,
                collections: ["Rendering"],
                collectionsUpdatedAt: .now
            )
        )

        await pair.pad.syncWithOtherDevices()
        XCTAssertNil(pair.pad.snapshot.articles.first { $0.material.id == ghostID })
        XCTAssertEqual(pair.pad.snapshot.placements[ghostID], ["Rendering"])

        let package = ImportPackage(
            material: Material(id: ghostID, kind: .article, title: "Ghost", sourceURL: URL(string: "https://example.com/ghost")!),
            sections: [],
            blocks: [],
            folders: ["Suggested"],
            body: "A body long enough to be a document."
        )
        let name = SHA256.hash(data: Data(ghostID.utf8)).map { String(format: "%02x", $0) }.joined() + ".tar"
        try writeDelivery(package, to: pair.cloud.appending(path: "deliveries").appending(path: name))

        await pair.pad.syncWithOtherDevices()
        XCTAssertEqual(pair.pad.snapshot.albums(of: ghostID), ["Rendering"])
        XCTAssertFalse(pair.pad.snapshot.albums(of: ghostID).contains("Suggested"))
    }

    func testJournalOnlyEventLogsContradictionWithoutMutatingPrimaryState() async throws {
        let pair = try await makePair()
        defer {
            try? FileManager.default.removeItem(at: pair.root)
            UserDefaults.standard.removeObject(forKey: "deviceID")
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }

        let url = try XCTUnwrap(URL(string: "https://example.com/contradiction"))
        try await pair.phone.storePlaceholder(for: .web(url))
        let itemID = try XCTUnwrap(pair.phone.snapshot.articles.first?.material.id)
        let earlier = Date(timeIntervalSince1970: 1000)
        let later = Date(timeIntervalSince1970: 2000)

        let store = PerArticleStateStore(cloudRoot: pair.cloud)
        try store.writeState(
            PerArticleState(
                itemID: itemID,
                isRead: false,
                isReadUpdatedAt: earlier
            )
        )

        let writer = LibraryFile(url: pair.root.appending(path: "writer-app"), cache: pair.root.appending(path: "writer-cache"))
        await writer.useCloudFolder(pair.cloud)
        try await writer.appendJournal(
            [JournalEvent(time: later, change: .progress(.setRead(true, itemID: itemID)))],
            device: "other-device"
        )

        await pair.pad.syncWithOtherDevices()

        await pair.pad.syncWithOtherDevices()
        XCTAssertFalse(pair.pad.progress.status(of: itemID).isRead)
        let catalogCache = pair.root.appending(path: "pad-cache/catalog.sqlite")
        XCTAssertFalse(FileManager.default.fileExists(atPath: catalogCache.path))
        let logURL = pair.pad.storageURL.appending(path: "contradictions.log")
        XCTAssertTrue(FileManager.default.fileExists(atPath: logURL.path))
        let logContent = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertTrue(logContent.contains(itemID))
        XCTAssertTrue(logContent.contains("field=isRead"))
        XCTAssertEqual(logContent.split(separator: "\n").count, 1)
    }

    func testAnnotationsAreRestoredAfterLocalCatalogLossFromPerArticleState() async throws {
        let pair = try await makePair()
        defer {
            try? FileManager.default.removeItem(at: pair.root)
            UserDefaults.standard.removeObject(forKey: "deviceID")
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }
        let url = try XCTUnwrap(URL(string: "https://example.com/annotated"))
        try await pair.phone.storePlaceholder(for: .web(url))
        let itemID = try XCTUnwrap(pair.phone.snapshot.articles.first?.material.id)
        let target = AnnotationTarget(materialID: itemID, piece: 0, text: "Still in iCloud")
        await pair.phone.apply(.mark(.highlight, target))
        await pair.phone.saveProgress()
        await pair.pad.syncWithOtherDevices()
        XCTAssertEqual(pair.pad.snapshot.annotations.count, 1)
        for name in ["state.json", "articles.json"] {
            try FileManager.default.removeItem(at: pair.pad.storageURL.appending(path: name))
        }

        UserDefaults.standard.set("pad", forKey: "deviceID")
        let restored = LibraryModel(storageURL: pair.pad.storageURL, cacheURL: pair.root.appending(path: "pad-cache"))
        await restored.load()

        XCTAssertEqual(restored.snapshot.annotations.map(\.text), ["Still in iCloud"])
    }

    func testTheCatalogRefreshesOnSync() async throws {
        let pair = try await makePair()
        defer {
            try? FileManager.default.removeItem(at: pair.root)
            UserDefaults.standard.removeObject(forKey: "deviceID")
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }

        let catalog = #"{"collections":[{"id":"c1","name":"Theory"}],"sources":[]}"#
        try Data(catalog.utf8).write(to: pair.cloud.appending(path: "catalog.json"))
        await pair.pad.syncWithOtherDevices()
        XCTAssertEqual(pair.pad.snapshot.browserCatalog?.collections.map(\.name), ["Theory"])

        let changed = #"{"collections":[{"id":"c1","name":"Theory"},{"id":"c2","name":"Design"}],"sources":[]}"#
        try Data(changed.utf8).write(to: pair.cloud.appending(path: "catalog.json"))
        await pair.pad.syncWithOtherDevices()
        XCTAssertEqual(pair.pad.snapshot.browserCatalog?.collections.map(\.name), ["Theory", "Design"])
    }

    func testAnAnnotationIsAvailableBeforeTheDiagnosticJournalFlushes() async throws {
        let pair = try await makePair()
        defer {
            try? FileManager.default.removeItem(at: pair.root)
            UserDefaults.standard.removeObject(forKey: "deviceID")
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }
        let target = AnnotationTarget(materialID: "article:pending", piece: 0, text: "Not flushed")
        await pair.phone.apply(.mark(.highlight, target))
        await pair.pad.syncWithOtherDevices()
        XCTAssertEqual(pair.pad.snapshot.annotations.map(\.text), ["Not flushed"])
    }

    private func writeDelivery(_ package: ImportPackage, to url: URL) throws {
        var archive = Data()
        func add(_ name: String, _ data: Data) {
            var header = [UInt8](repeating: 0, count: 512)
            func put(_ text: String, at offset: Int) {
                for (index, byte) in text.utf8.enumerated() {
                    header[offset + index] = byte
                }
            }
            put(name, at: 0)
            put("0000644", at: 100)
            put("0000000", at: 108)
            put("0000000", at: 116)
            put(String(format: "%011o", data.count), at: 124)
            put("00000000000", at: 136)
            put("        ", at: 148)
            put("0", at: 156)
            put("ustar", at: 257)
            put("00", at: 263)
            put(String(format: "%06o", header.reduce(0) { $0 + Int($1) }), at: 148)
            archive.append(contentsOf: header)
            archive.append(data)
            archive.append(Data(count: (512 - data.count % 512) % 512))
        }
        add("package.json", try JSONEncoder().encode(package))
        archive.append(Data(count: 1024))
        try archive.write(to: url)
    }
}

import REEDCore
import XCTest
@testable import REED

@MainActor
final class LibraryModelTests: XCTestCase {
    private func makeModel() -> (model: LibraryModel, root: URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "model-\(UUID().uuidString)")
        let model = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        return (model, root)
    }

    func testOpeningANoteKeepsTheLastReadingOrPlaybackPosition() {
        let (model, root) = makeModel()
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let positions: [(ReadingPosition, ReadingPosition, Int?)] = [
            (.piece(8), .piece(2), 10),
            (ReadingPosition(blockID: "clip", videoSeconds: 70), ReadingPosition(blockID: "clip", videoSeconds: 3), nil)
        ]
        for (saved, note, count) in positions {
            model.apply(.savePosition(saved, itemID: "item", progress: 0.8))
            let jump = model.opening("item", at: note, textCount: count, showsLine: false)
            XCTAssertEqual(jump.destination, note)
            XCTAssertEqual(jump.resume, saved)
            XCTAssertEqual(model.opening("item", at: nil, textCount: count, showsLine: false).destination, saved)
        }
    }

    func testAnEmptyLibraryLoadsReadyWithoutAFolder() async {
        UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        let (model, root) = makeModel()
        defer { try? FileManager.default.removeItem(at: root) }

        await model.load()
        XCTAssertEqual(model.loadState, .ready)
        XCTAssertEqual(model.phase, .needsFolder)
        XCTAssertNil(model.cloudFolder)
        XCTAssertTrue(model.queries.unsortedItems.isEmpty)
    }

    func testALinkedFolderAndAKeptLinkShowUpInTheCatalog() async throws {
        UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        let (model, root) = makeModel()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)

        await model.load()
        try await model.linkLibraryFolder(cloud) { _ in }
        XCTAssertEqual(model.cloudFolder?.standardizedFileURL, cloud.standardizedFileURL)
        XCTAssertEqual(model.phase, .ready)

        let url = try XCTUnwrap(URL(string: "https://dl.acm.org/doi/3"))
        try await model.storePlaceholder(for: .web(url))
        XCTAssertEqual(model.snapshot.articles.count, 1)
        XCTAssertEqual(model.queries.unsortedItems.count, 1)
    }

    func testSearchFindsAMaterialByItsAddressAndANoteByItsWords() async throws {
        UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        let (model, root) = makeModel()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        await model.load()
        try await model.linkLibraryFolder(cloud) { _ in }
        let url = try XCTUnwrap(URL(string: "https://example.com/quantum-widgets"))
        try await model.storePlaceholder(for: .web(url))
        let itemID = try XCTUnwrap(model.snapshot.articles.first?.material.id)
        await model.apply(.note("a thought about entropy", AnnotationTarget(materialID: itemID, piece: 3, text: "Some text here.")))

        let byTitle = await model.search("quantum")
        XCTAssertEqual(byTitle.map(\.source), [.material])
        XCTAssertEqual(byTitle.first?.itemID, itemID)

        let byNote = await model.search("entropy")
        XCTAssertEqual(byNote.map(\.source), [.annotation])
        XCTAssertEqual(byNote.first?.piece, 3)
        XCTAssertTrue(byNote.first?.text.contains("entropy") == true)
        XCTAssertEqual(byNote.first?.span.map { (("a thought about entropy" as NSString).substring(with: NSRange(location: $0.start, length: $0.length))) }, "entropy")

        let nothing = await model.search("nothing of the kind")
        XCTAssertTrue(nothing.isEmpty)
    }

    func testUnreadableSearchFilesKeepUsableHitsAndRetryAfterRepair() async throws {
        let (model, root) = makeModel()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        await model.load()
        try await model.linkLibraryFolder(cloud) { _ in }
        let package = ImportPackage(
            material: Material(id: "article:drinks", kind: .article, title: "Drinks", sourceURL: nil),
            sections: [],
            blocks: [],
            body: "Green tea."
        )
        let archive = root.appending(path: "drinks.tar")
        try writeDelivery(package, to: archive)
        try await model.store(archive: archive)
        let folder = model.storageURL.appending(path: "search")
        let damaged = folder.appending(path: "broken.json")
        try Data("broken".utf8).write(to: damaged)
        let usable = await model.search("tea")
        XCTAssertTrue(usable.contains { $0.source == .text })
        XCTAssertTrue(model.searchIncomplete)
        let missing = await model.search("coffee")
        XCTAssertTrue(missing.isEmpty)
        XCTAssertTrue(model.searchIncomplete)
        try FileManager.default.moveItem(at: damaged, to: root.appending(path: "broken"))
        let retry = await model.search("coffee")
        XCTAssertTrue(retry.isEmpty)
        XCTAssertFalse(model.searchIncomplete)
    }

    func testWarmSearchTracksImportsReplacementsAndRemoval() async throws {
        let (model, root) = makeModel()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        await model.load()
        try await model.linkLibraryFolder(cloud) { _ in }
        let material = Material(id: "article:warm", kind: .article, title: "Cooking", sourceURL: nil)
        let archive = root.appending(path: "recipe.tar")
        var previous = "unused"
        for word in ["nutmeg", "ginger", "cloves"] {
            let before = await model.search(word)
            XCTAssertTrue(before.isEmpty)
            let package = ImportPackage(
                material: material,
                sections: [],
                blocks: [],
                body: "Mix in some \(word)."
            )
            try writeDelivery(package, to: archive)
            try await model.store(archive: archive)
            let current = await model.search(word)
            XCTAssertEqual(current.filter { $0.source == .text }.map(\.itemID), [material.id])
            let stale = await model.search(previous)
            XCTAssertTrue(stale.isEmpty)
            previous = word
        }
        let searchFolder = model.storageURL.appending(path: "search")
        let files = try FileManager.default.contentsOfDirectory(at: searchFolder, includingPropertiesForKeys: nil)
        let cached = try XCTUnwrap(files.first { $0.pathExtension == "json" })
        let oldBody = try Data(contentsOf: cached)
        await model.apply(.delete(itemID: material.id))
        try oldBody.write(to: cached)
        let removed = await model.search(previous)
        XCTAssertTrue(removed.isEmpty)
    }

    func testAReindexGivesAnOldMaterialItsSearchBodyBack() async throws {
        UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        let (model, root) = makeModel()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }
        let cloud = root.appending(path: "REED")
        let package = ImportPackage(
            material: Material(id: "article:reindex", kind: .article, title: "Old Timer", sourceURL: URL(string: "https://example.com/old")!),
            sections: [],
            blocks: [],
            body: "A paragraph about a waffle iron."
        )
        let folder = PerArticleStateStore(cloudRoot: cloud).itemFolder(for: package.material.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(package).write(to: folder.appending(path: PerArticleStateStore.packageFileName))

        await model.load()
        try await model.linkLibraryFolder(cloud) { _ in }
        let itemID = package.material.id
        let found = await model.search("waffle")
        XCTAssertEqual(found.first?.source, .text)

        await LibraryFile(url: model.storageURL).removeSearchBody(itemID)

        await model.reindexSearch()
        let hits = await model.search("waffle")
        XCTAssertEqual(hits.first?.source, .text)
        XCTAssertEqual(hits.first?.itemID, itemID)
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

    func testOpenMarksWaitForTheProgressBatch() async {
        UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        let (model, root) = makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.load()

        model.apply(.open(itemID: "article:one"))
        model.apply(.openGroup(id: AlbumSummary.id(.albums, "Reading")))

        XCTAssertNil(model.progress.readings["article:one"]?.openedAt)
        XCTAssertTrue(model.progress.groupsOpened.isEmpty)

        await model.saveProgress()

        XCTAssertNotNil(model.progress.readings["article:one"]?.openedAt)
        XCTAssertNotNil(model.progress.groupsOpened[AlbumSummary.id(.albums, "Reading")])
    }

    func testAnImmediateProgressChangeFoldsTheWaitingOnes() async {
        UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        let (model, root) = makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.load()

        model.apply(.open(itemID: "article:two"))
        model.apply(.setRead(true, itemID: "article:two"))

        XCTAssertNotNil(model.progress.readings["article:two"]?.openedAt)
        XCTAssertTrue(model.progress.readings["article:two"]?.isRead == true)
    }

    func testDeletingAMaterialTakesItsDeliveryOutOfTheFolder() async throws {        UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        let (model, root) = makeModel()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removeObject(forKey: "cloudFolderBookmark")
        }
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        try await model.linkLibraryFolder(cloud) { _ in }
        let url = try XCTUnwrap(URL(string: "https://dl.acm.org/doi/4"))
        try await model.storePlaceholder(for: .web(url))
        let entry = try XCTUnwrap(model.snapshot.articles.first)
        let packageURL = PerArticleStateStore(cloudRoot: cloud).packageFileURL(for: entry.material.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: packageURL.path))

        await model.apply(.delete(itemID: entry.material.id))

        XCTAssertTrue(model.snapshot.articles.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: packageURL.path))
    }

    func testReportFailureDismissFailureAndClosePreviewUpdateModelState() async throws {
        let (model, root) = makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        model.reportFailure(title: "Couldn’t download", message: "Timed out")
        XCTAssertEqual(model.failure, Failure(title: "Couldn’t download", message: "Timed out"))

        model.dismissFailure()
        XCTAssertNil(model.failure)

        let originalFile = root.appending(path: "sample.pdf")
        try Data("pdf".utf8).write(to: originalFile)
        await model.preview(originalFile)
        XCTAssertEqual(model.previewedOriginal, originalFile)

        model.closePreview()
        XCTAssertNil(model.previewedOriginal)
    }

    func testReindexSearchSkipsLinksAndDoesNotExtractArticleMedia() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "reindex-skip-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        let deliveries = cloud.appending(path: "deliveries")
        try FileManager.default.createDirectory(at: deliveries, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let articlePackage = ImportPackage(
            material: Material(id: "article:nomedia", kind: .article, title: "No Unpack", sourceURL: URL(string: "https://example.com/nomedia")!),
            sections: [],
            blocks: [],
            body: "![hero](images/hero.png)\n\nUnique xylophone paragraph."
        )
        let itemFolder = PerArticleStateStore(cloudRoot: cloud).itemFolder(for: "article:nomedia")
        try FileManager.default.createDirectory(at: itemFolder.appending(path: "images"), withIntermediateDirectories: true)
        try Data("png-bytes".utf8).write(to: itemFolder.appending(path: "images/hero.png"))
        try JSONEncoder().encode(articlePackage).write(to: itemFolder.appending(path: PerArticleStateStore.packageFileName))

        let model = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await model.load()
        try await model.storePlaceholder(for: .web(try XCTUnwrap(URL(string: "https://example.com/just-a-link"))))

        let file = LibraryFile(url: model.storageURL, cache: root.appending(path: "cache"))
        await file.removeSearchBody("article:nomedia")

        await model.reindexSearch()

        let hasArticleBody = await file.hasSearchBody("article:nomedia")
        XCTAssertTrue(hasArticleBody)

        let articleEntry = try XCTUnwrap(model.snapshot.articles.first { $0.material.id == "article:nomedia" })
        let unpacked = await file.isUnpacked(articleEntry)
        XCTAssertFalse(unpacked)

        let linkEntry = try XCTUnwrap(model.snapshot.articles.first { $0.material.kind == .link })
        let hasLinkBody = await file.hasSearchBody(linkEntry.material.id)
        XCTAssertFalse(hasLinkBody)
    }

    func testMacDevStorageSkipsFolderPickerAndLoadsReadyDirectly() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mac-dev-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let model = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        XCTAssertFalse(model.requiresUserFolderSelection)
        await model.load()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.cloudFolder?.standardizedFileURL, cloud.standardizedFileURL)
    }

    func testConcurrentLocalProgressUpdateSurvivesSyncWithoutStaleOverwrite() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "progress-race-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let model = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await model.load()

        let store = PerArticleStateStore(cloudRoot: cloud)
        try store.writeState(
            PerArticleState(
                itemID: "article:other",
                isRead: true,
                isReadUpdatedAt: .now
            )
        )

        model.apply(.savePosition(.piece(12), itemID: "article:live", progress: 0.75))
        let first = Task.immediate {
            await model.syncWithOtherDevices()
        }
        XCTAssertEqual(model.syncState, .syncing)
        await model.syncWithOtherDevices()
        XCTAssertNotEqual(model.syncState, .syncing)
        await first.value

        XCTAssertEqual(model.progress.positions["article:live"], .piece(12))
        XCTAssertEqual(model.progress.readings["article:other"]?.isRead, true)
    }

    func testObservedFolderChangeAutomaticallyCatchesUpWaitingDownloads() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "catchup-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        let deliveries = cloud.appending(path: "deliveries")
        try FileManager.default.createDirectory(at: deliveries, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let pendingFolder = PerArticleStateStore(cloudRoot: cloud).itemFolder(for: "article:arrived")
        try FileManager.default.createDirectory(at: pendingFolder, withIntermediateDirectories: true)
        let placeholder = pendingFolder.appending(path: ".package.json.icloud")
        try Data("stub".utf8).write(to: placeholder)

        let model = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await model.load()
        XCTAssertEqual(model.syncState, .waiting(1))

        try FileManager.default.removeItem(at: placeholder)
        let arrivedPackage = ImportPackage(
            material: Material(id: "article:arrived", kind: .article, title: "Arrived", sourceURL: URL(string: "https://example.com/arrived")!),
            sections: [],
            blocks: [],
            body: "Downloaded from iCloud."
        )
        try JSONEncoder().encode(arrivedPackage).write(to: pendingFolder.appending(path: PerArticleStateStore.packageFileName))

        model.handleObservedFolderChange()
        let deadline = ContinuousClock.now + .seconds(5)
        while model.syncState != .idle && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }

        XCTAssertEqual(model.syncState, .idle)
        XCTAssertTrue(model.snapshot.articles.contains { $0.material.id == "article:arrived" })
    }
}

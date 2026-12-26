import Foundation
@testable import REEDCore
import XCTest
import os

final class FolderFirstStorageTests: XCTestCase {
    private final class MemoryBookmarkStorage: BookmarkStorage, @unchecked Sendable {
        private var stored: Data?

        func loadBookmark() -> Data? {
            stored
        }

        func saveBookmark(_ data: Data) {
            stored = data
        }

        func clearBookmark() {
            stored = nil
        }
    }

    private final class ScopeSpy: SecurityScopeControlling, @unchecked Sendable {
        private(set) var started: [URL] = []
        private(set) var stopped: [URL] = []

        func startAccessing(_ url: URL) -> Bool {
            started.append(url)
            return true
        }

        func stopAccessing(_ url: URL) {
            stopped.append(url)
        }
    }

    private func makeTempRoot(_ prefix: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    func testObservationFollowsCreatedAndReplacedLibraryDirectories() throws {
        let root = try makeTempRoot("observer")
        let storage = DevFolderStorage(platform: .mac, overrideRoot: root)
        let pending = OSAllocatedUnfairLock(initialState: Optional<XCTestExpectation>.none)
        let observation = storage.startObservingChanges {
            let change = pending.withLock { current in
                defer {
                    current = nil
                }
                return current
            }
            change?.fulfill()
        }
        defer {
            observation.cancel()
        }

        func expectChange(_ description: String, write: () throws -> Void) throws {
            let event = expectation(description: description)
            pending.withLock { $0 = event }
            try write()
            wait(for: [event], timeout: 1)
        }

        for name in ["items", "deliveries", "originals"] {
            let directory = root.appending(path: name)
            for version in 1...2 {
                try expectChange("Create \(name) version \(version)") {
                    if version == 2 {
                        try FileManager.default.moveItem(at: directory, to: root.appending(path: "old-\(name)"))
                    }
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                }
                for index in 1...2 {
                    try expectChange("Write \(index) in \(name) version \(version)") {
                        try Data("value".utf8).write(to: directory.appending(path: "\(index).json"))
                    }
                }
            }
        }
    }

    func testDevFolderStorageSkipsPickerOnMacAndRequiresPickerOnIOS() throws {
        let tempRoot = try makeTempRoot("dev-storage")
        let macStorage = DevFolderStorage(platform: .mac, overrideRoot: tempRoot)
        XCTAssertFalse(macStorage.requiresUserFolderSelection)
        XCTAssertEqual(macStorage.resolveRootURL(), tempRoot)

        let defaultMacRoot = DevFolderStorage.defaultMacRootURL(homeDirectory: tempRoot)
        XCTAssertEqual(
            defaultMacRoot.path,
            tempRoot.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/REED").path
        )

        let bookmarkStore = MemoryBookmarkStorage()
        let scopeSpy = ScopeSpy()
        let iosStorage = DevFolderStorage(
            platform: .ios,
            overrideRoot: nil,
            bookmarkStore: bookmarkStore,
            scopeController: scopeSpy
        )
        XCTAssertTrue(iosStorage.requiresUserFolderSelection)
        XCTAssertNil(iosStorage.resolveRootURL())

        let firstFolder = tempRoot.appending(path: "First", directoryHint: .isDirectory)
        let secondFolder = tempRoot.appending(path: "Second", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: firstFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: true)

        _ = try iosStorage.adoptFolder(firstFolder)
        XCTAssertEqual(scopeSpy.started, [firstFolder])
        XCTAssertEqual(scopeSpy.stopped, [])

        _ = try iosStorage.adoptFolder(secondFolder)
        XCTAssertEqual(scopeSpy.started, [firstFolder, secondFolder])
        XCTAssertEqual(scopeSpy.stopped, [firstFolder])

        iosStorage.stopAccessingActiveRoot()
        XCTAssertEqual(scopeSpy.stopped, [firstFolder, secondFolder])
    }

    func testUbiquityContainerStorageResolvesDocumentsWithoutFolderPicker() throws {
        let fakeContainer = try makeTempRoot("ubiquity")
        let storage = UbiquityContainerStorage { _ in
            fakeContainer
        }
        XCTAssertFalse(storage.requiresUserFolderSelection)
        XCTAssertTrue(UbiquityContainerStorage.isDocumentScopePublic)
        let resolved = try XCTUnwrap(storage.resolveRootURL())
        XCTAssertEqual(resolved.standardizedFileURL, fakeContainer.appending(path: "Documents").standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: resolved.path))

        let releasePort = LibraryStorageFactory.defaultPort(isDebugBuild: false, platform: .ios) { _ in
            fakeContainer
        }
        XCTAssertFalse(releasePort.requiresUserFolderSelection)
        XCTAssertTrue(releasePort is UbiquityContainerStorage)

        let selfHostedReleaseMacPort = LibraryStorageFactory.defaultPort(isDebugBuild: false, platform: .mac) { _ in
            nil
        }
        XCTAssertFalse(selfHostedReleaseMacPort.requiresUserFolderSelection)
        XCTAssertTrue(selfHostedReleaseMacPort is DevFolderStorage)

        let selfHostedReleaseIOSPort = LibraryStorageFactory.defaultPort(isDebugBuild: false, platform: .ios) { _ in
            nil
        }
        XCTAssertTrue(selfHostedReleaseIOSPort.requiresUserFolderSelection)
        XCTAssertTrue(selfHostedReleaseIOSPort is DevFolderStorage)

        let debugIOSPort = LibraryStorageFactory.defaultPort(isDebugBuild: true, platform: .ios)
        XCTAssertTrue(debugIOSPort.requiresUserFolderSelection)
        XCTAssertTrue(debugIOSPort is DevFolderStorage)

        let debugMacPort = LibraryStorageFactory.defaultPort(isDebugBuild: true, platform: .mac)
        XCTAssertFalse(debugMacPort.requiresUserFolderSelection)
        XCTAssertTrue(debugMacPort is DevFolderStorage)
    }

    func testPerArticleStateMergeResolvesFieldsDeterministicallyWithTombstones() throws {
        let t1 = Date(timeIntervalSince1970: 100)
        let t2 = Date(timeIntervalSince1970: 200)
        let t3 = Date(timeIntervalSince1970: 300)

        let keptAnnotation = Annotation(
            materialID: "article:1",
            piece: 1,
            text: "Kept quote",
            note: "Good point",
            updatedAt: t1
        )
        let deletedAnnotation = Annotation(
            materialID: "article:1",
            piece: 2,
            text: "Old quote",
            note: "Remove me",
            updatedAt: t1
        )
        let addedOnRemote = Annotation(
            materialID: "article:1",
            piece: 3,
            text: "Remote quote",
            note: "From iPad",
            updatedAt: t2
        )

        let local = PerArticleState(
            itemID: "article:1",
            position: .piece(8),
            positionUpdatedAt: t2,
            progress: 0.4,
            lastOpened: t2,
            lastOpenedUpdatedAt: t2,
            readThrough: 7,
            readThroughUpdatedAt: t2,
            isRead: false,
            isReadUpdatedAt: t1,
            annotations: [keptAnnotation, deletedAnnotation],
            deletedAnnotationTimestamps: [:],
            collections: ["Reading"],
            collectionsUpdatedAt: t1,
            customTitle: "Local Title",
            customTitleUpdatedAt: t1
        )

        let remote = PerArticleState(
            itemID: "article:1",
            position: .piece(4),
            positionUpdatedAt: t1,
            progress: 0.2,
            lastOpened: t1,
            lastOpenedUpdatedAt: t1,
            readThrough: 3,
            readThroughUpdatedAt: t1,
            isRead: true,
            isReadUpdatedAt: t3,
            annotations: [addedOnRemote],
            deletedAnnotationTimestamps: [deletedAnnotation.id: t2],
            collections: [],
            collectionsUpdatedAt: t2,
            customTitle: "Remote Title",
            customTitleUpdatedAt: t3
        )

        let root = try makeTempRoot("conflicts")
        let current = root.appending(path: "state.json")
        let incoming = root.appending(path: "remote.json")
        let damaged = root.appending(path: "damaged.json")
        let original = try JSONEncoder().encode(local)
        try original.write(to: current)
        try JSONEncoder().encode(remote).write(to: incoming)
        try Data("{".utf8).write(to: damaged)

        XCTAssertThrowsError(try PerArticleStateStore.resolveVersions(
            at: current,
            conflicts: [incoming, damaged],
            merging: PerArticleState.merged
        ))
        XCTAssertEqual(try Data(contentsOf: current), original)
        let merged = try PerArticleStateStore.resolveVersions(
            at: current,
            conflicts: [incoming],
            merging: PerArticleState.merged
        )
        XCTAssertEqual(merged, PerArticleState.merged(remote, with: local))
        XCTAssertEqual(try JSONDecoder().decode(PerArticleState.self, from: Data(contentsOf: current)), merged)
        XCTAssertEqual(merged.position, .piece(8))
        XCTAssertEqual(merged.lastOpened, t2)
        XCTAssertTrue(merged.isRead)
        XCTAssertEqual(merged.readThrough, 7)
        XCTAssertEqual(merged.collections, [])
        XCTAssertEqual(merged.customTitle, "Remote Title")
        XCTAssertEqual(Set(merged.annotations.map(\.id)), Set([keptAnnotation.id, addedOnRemote.id]))
        XCTAssertEqual(merged.deletedAnnotationTimestamps[deletedAnnotation.id], t2)
    }

    func testUnreadableLibraryStateSurvivesAnAttemptedWrite() throws {
        let root = try makeTempRoot("unreadable")
        let store = PerArticleStateStore(cloudRoot: root)
        let state = PerArticleState(itemID: "article:1")
        let article = store.stateFileURL(for: state.itemID)
        let damaged = Data("{".utf8)
        try CoordinatedFileIO.writeAtomically(damaged, to: article)
        try CoordinatedFileIO.writeAtomically(damaged, to: store.collectionsFileURL)

        XCTAssertThrowsError(try store.writeState(state))
        XCTAssertThrowsError(try store.writeCollections(CollectionsIndex()))
        XCTAssertEqual(try Data(contentsOf: article), damaged)
        XCTAssertEqual(try Data(contentsOf: store.collectionsFileURL), damaged)
    }

    func testCloudOnlyStateCannotBeReplacedWithFreshDefaults() throws {
        let root = try makeTempRoot("evicted")
        let store = PerArticleStateStore(cloudRoot: root)
        let state = PerArticleState(itemID: "article:1")
        let article = store.stateFileURL(for: state.itemID)
        for file in [article, store.collectionsFileURL] {
            try CoordinatedFileIO.writeAtomically(Data(), to: CloudFolder.placeholderURL(for: file))
        }
        XCTAssertThrowsError(try store.writeState(state))
        XCTAssertThrowsError(try store.writeCollections(CollectionsIndex()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: article.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.collectionsFileURL.path))
    }

    func testCollectionsIndexMergesUnionAndTombstones() throws {
        let t1 = Date(timeIntervalSince1970: 100)
        let t2 = Date(timeIntervalSince1970: 200)
        let t3 = Date(timeIntervalSince1970: 300)

        var local = CollectionsIndex()
        local.upsert("ML", at: t1)
        local.upsert("Old", at: t1)
        local.upsert("To rename", at: t1)

        var remote = local
        remote.rename("To rename", to: "Reading", at: t2)
        remote.upsert("Design", at: t2)
        remote.delete("Old", at: t3)

        local.upsert("Writing", at: t3)
        for versions in [[local, remote], [remote, local]] {
            let store = PerArticleStateStore(cloudRoot: try makeTempRoot("collections"))
            for version in versions {
                try store.writeCollections(version)
            }
            XCTAssertEqual(try store.readCollections().activeNames, ["ML", "Reading", "Design", "Writing"])
        }
    }

    func testOneShotMigrationWritesPerArticleStateWithoutSyncedIndexJson() throws {
        let cloudRoot = try makeTempRoot("migration")
        var snapshot = LibrarySnapshot()
        let package = ImportPackage(
            material: Material(id: "article:m1", kind: .article, title: "Migrated", sourceURL: URL(string: "https://example.com/m1")!),
            sections: [],
            blocks: [],
            folders: ["Theory"],
            body: "Body text."
        )
        try snapshot.importPackage(package, at: Date(timeIntervalSince1970: 500))
        snapshot = try snapshot.applying(.note("Keep this", AnnotationTarget(materialID: "article:m1", piece: 0, text: "Body text.")))

        var progress = ReadingProgress()
        progress = progress.applying(.savePosition(.piece(5), itemID: "article:m1", progress: 0.5))
        progress = progress.applying(.setRead(true, itemID: "article:m1"))

        let result = try PerArticleStateMigration.migrate(snapshot: snapshot, progress: progress, into: cloudRoot)
        XCTAssertEqual(result.migratedItemCount, 1)
        XCTAssertEqual(result.migratedCollectionCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloudRoot.appending(path: "index.json").path))

        let store = PerArticleStateStore(cloudRoot: cloudRoot)
        let restored = try XCTUnwrap(store.readState(for: "article:m1"))
        XCTAssertTrue(restored.isRead)
        XCTAssertEqual(restored.position, .piece(5))
        XCTAssertEqual(restored.collections, ["Theory"])
        XCTAssertEqual(restored.annotations.map(\.note), ["Keep this"])
        XCTAssertEqual(try store.readCollections().activeNames, ["Theory"])
    }

    func testLocalCatalogCacheIncrementalRefreshParsesZeroUnchangedItemsAndRebuildsAfterDeletion() throws {
        let root = try makeTempRoot("sqlite-cache")
        let databaseURL = root.appending(path: "catalog.sqlite")
        let cache = try LocalCatalogCache(databaseURL: databaseURL)

        let resourceValues = try databaseURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(resourceValues.isExcludedFromBackup, true)

        let t1 = Date(timeIntervalSince1970: 1000)
        let t2 = Date(timeIntervalSince1970: 2000)

        let entryA = CatalogDiskEntry(
            id: "a",
            path: "/cloud/items/a",
            contentMtime: t1,
            stateMtime: t1,
            isPlaceholder: false,
            fallbackTitle: "a"
        )
        let entryB = CatalogDiskEntry(
            id: "b",
            path: "/cloud/items/b",
            contentMtime: t1,
            stateMtime: t1,
            isPlaceholder: false,
            fallbackTitle: "b"
        )

        var parsedIDs: [String] = []
        let firstStats = try cache.refresh(from: [entryA, entryB]) { entry in
            parsedIDs.append(entry.id)
            return ParsedCatalogItem(
                row: CachedCatalogRow(
                    id: "article:\(entry.id)",
                    path: entry.path,
                    title: "Title \(entry.id)",
                    snippet: "Unique phrase for \(entry.id)",
                    collections: ["Core"]
                ),
                bodyText: "Full body text containing quantum_\(entry.id)"
            )
        }
        XCTAssertEqual(firstStats, CatalogRefreshStats(parsed: 2, skipped: 0, placeholders: 0, removed: 0))
        XCTAssertEqual(parsedIDs, ["a", "b"])
        XCTAssertEqual(try cache.searchFTS("quantum_a"), ["a"])

        parsedIDs = []
        let secondStats = try cache.refresh(from: [entryA, entryB]) { entry in
            parsedIDs.append(entry.id)
            return ParsedCatalogItem(row: CachedCatalogRow(id: entry.id, path: entry.path, title: "Should not run"))
        }
        XCTAssertEqual(secondStats, CatalogRefreshStats(parsed: 0, skipped: 2, placeholders: 0, removed: 0))
        XCTAssertTrue(parsedIDs.isEmpty)

        let updatedEntryB = CatalogDiskEntry(
            id: "b",
            path: "/cloud/items/b",
            contentMtime: t1,
            stateMtime: t2,
            isPlaceholder: false,
            fallbackTitle: "b"
        )
        parsedIDs = []
        let thirdStats = try cache.refresh(from: [entryA, updatedEntryB]) { entry in
            parsedIDs.append(entry.id)
            return ParsedCatalogItem(
                row: CachedCatalogRow(id: entry.id, path: entry.path, title: "Updated B"),
                bodyText: "Updated body"
            )
        }
        XCTAssertEqual(thirdStats, CatalogRefreshStats(parsed: 1, skipped: 1, placeholders: 0, removed: 0))
        XCTAssertEqual(parsedIDs, ["b"])
        XCTAssertEqual(try cache.row(for: "b")?.title, "Updated B")

        let dropStats = try cache.refresh(from: [updatedEntryB]) { entry in
            ParsedCatalogItem(row: CachedCatalogRow(id: entry.id, path: entry.path, title: "Updated B"))
        }
        XCTAssertEqual(dropStats, CatalogRefreshStats(parsed: 0, skipped: 1, placeholders: 0, removed: 1))
        XCTAssertNil(try cache.row(for: "a"))

        cache.close()
        for suffix in ["", "-wal", "-shm"] {
            let fileURL = URL(filePath: databaseURL.path + suffix)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.removeItem(at: fileURL)
            }
        }
        let rebuiltCache = try LocalCatalogCache(databaseURL: databaseURL)
        let rebuildStats = try rebuiltCache.refresh(from: [entryA, updatedEntryB]) { entry in
            ParsedCatalogItem(row: CachedCatalogRow(id: entry.id, path: entry.path, title: "Rebuilt \(entry.id)"))
        }
        XCTAssertEqual(rebuildStats.parsed, 2)
        XCTAssertEqual(try rebuiltCache.allRows().count, 2)
    }

    func testICloudPlaceholderStubDecodesIntoImmediatePlaceholderRow() throws {
        let root = try makeTempRoot("icloud-stub")
        let deliveries = root.appending(path: "deliveries")
        try FileManager.default.createDirectory(at: deliveries, withIntermediateDirectories: true)

        let stubURL = deliveries.appending(path: ".paper-42.tar.icloud")
        try Data("stub".utf8).write(to: stubURL)

        XCTAssertTrue(CloudFolder.isPlaceholder(stubURL))
        XCTAssertEqual(CloudFolder.decodedName(of: ".paper-42.tar.icloud"), "paper-42.tar")
        XCTAssertEqual(CloudFolder.decodedURL(of: stubURL).lastPathComponent, "paper-42.tar")

        let diskEntries = try LocalCatalogCache.scanDiskEntries(in: root)
        XCTAssertEqual(diskEntries.count, 1)
        XCTAssertEqual(diskEntries[0].id, "paper-42")
        XCTAssertTrue(diskEntries[0].isPlaceholder)

        let cache = try LocalCatalogCache(databaseURL: root.appending(path: "catalog.sqlite"))
        let stats = try cache.refresh(from: diskEntries) { _ in
            XCTFail("Placeholder stubs must not be parsed as local packages")
            return ParsedCatalogItem(row: CachedCatalogRow(id: "fail", path: "", title: "fail"))
        }
        XCTAssertEqual(stats.placeholders, 1)
        XCTAssertEqual(stats.parsed, 0)

        let row = try XCTUnwrap(cache.row(for: "paper-42"))
        XCTAssertEqual(row.downloadState, .placeholder)
        XCTAssertEqual(row.title, "paper-42")
    }

    func testJournalAuditLogsContradictionsWithoutMutatingPrimaryState() throws {
        let root = try makeTempRoot("journal-audit")
        let t1 = Date(timeIntervalSince1970: 100)
        let t2 = Date(timeIntervalSince1970: 200)

        let primaryState = PerArticleState(
            itemID: "article:1",
            isRead: false,
            isReadUpdatedAt: t1,
            collections: [],
            collectionsUpdatedAt: t1
        )
        let states = ["article:1": primaryState]

        let events = [
            JournalEvent(time: t2, change: .progress(.setRead(true, itemID: "article:1")))
        ]

        let contradictions = JournalAudit.detectContradictions(events: events, states: states)
        XCTAssertEqual(contradictions.count, 1)
        XCTAssertEqual(Set(contradictions.map(\.field)), Set(["isRead"]))
        XCTAssertFalse(states["article:1"]?.isRead ?? true)

        let logURL = root.appending(path: "contradictions.log")
        try JournalAudit.writeLog(contradictions, to: logURL)
        try JournalAudit.writeLog(contradictions.reversed(), to: logURL)
        let loggedText = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertEqual(loggedText.split(separator: "\n").count, contradictions.count)
        XCTAssertTrue(loggedText.contains("item=article:1"))
        XCTAssertTrue(loggedText.contains("field=isRead"))

        let newerState = PerArticleState(
            itemID: "article:1",
            isRead: false,
            isReadUpdatedAt: Date(timeIntervalSince1970: 300)
        )
        XCTAssertTrue(JournalAudit.detectContradictions(events: events, states: ["article:1": newerState]).isEmpty)
        try JournalAudit.writeLog([], to: logURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: logURL.path))
    }

    func testLegacyArchivedStateAndJournalDecodeIntoReadState() throws {
        let legacyStateJSON = Data(#"{"itemID":"article:legacy","archivedAt":200,"archivedAtUpdatedAt":200,"isRead":false,"isReadUpdatedAt":100,"folded":[],"annotations":[],"deletedAnnotationTimestamps":[]}"#.utf8)
        let decodedState = try JSONDecoder().decode(PerArticleState.self, from: legacyStateJSON)
        XCTAssertTrue(decodedState.isRead)
        XCTAssertEqual(decodedState.isReadUpdatedAt, Date(timeIntervalSinceReferenceDate: 200))

        let reencoded = String(decoding: try JSONEncoder().encode(decodedState), as: UTF8.self)
        XCTAssertFalse(reencoded.contains("archivedAt"))

        let legacyEventJSON = Data(#"{"time":300,"change":{"library":{"_0":{"setArchived":{"_0":true,"itemID":"article:legacy"}}}}}"#.utf8)
        let decodedEvent = try JSONDecoder().decode(JournalEvent.self, from: legacyEventJSON)
        XCTAssertEqual(decodedEvent.change, .progress(.setRead(true, itemID: "article:legacy")))
    }

    func testServerIssueCodesSelectTheRightRetryAndKeepTechnicalDetailsOutOfSummaries() {
        let cases: [(String, UserFacingIssue.RetryKind)] = [
            ("access_denied", .importJob),
            ("site_unavailable", .importJob),
            ("assets_unavailable", .importJob),
            ("captions_missing", .captions),
            ("narration_failed", .narration)
        ]
        for (code, action) in cases {
            let issue = UserFacingIssue.from(code: code, message: "technical detail")
            XCTAssertEqual(issue.code, code)
            XCTAssertEqual(issue.retryAction, action)
            XCTAssertEqual(issue.detail, "technical detail")
            XCTAssertNotEqual(issue.summary, issue.detail)
        }
    }

    func testUserFacingIssueMapsKnownCodesAndStripsRawStackTraces() {
        let captionsIssue = UserFacingIssue.from(
            code: "captions_rate_limited",
            message: "HTTP 429 from YouTube timedtext",
            detail: "Full yt-dlp traceback line 1\nline 2",
            severity: .warning
        )
        XCTAssertEqual(captionsIssue.severity, .warning)
        XCTAssertEqual(captionsIssue.retryAction, .captions)
        XCTAssertEqual(captionsIssue.summary, "YouTube temporarily rate-limited captions.")
        XCTAssertTrue(captionsIssue.developerReport.contains("Full yt-dlp traceback"))

        let tracebackIssue = UserFacingIssue.from(
            code: nil,
            message: "Traceback (most recent call last):\n  File \"foo.py\", line 10",
            detail: "Traceback (most recent call last):\n  File \"foo.py\", line 10",
            retryAction: .importJob
        )
        XCTAssertEqual(tracebackIssue.summary, "Companion hit an unexpected error.")
        XCTAssertTrue(tracebackIssue.detail.contains("foo.py"))

        let networkIssue = UserFacingIssue.from(error: URLError(.notConnectedToInternet), retryAction: .sync)
        XCTAssertEqual(networkIssue.code, "network_offline")
        XCTAssertEqual(networkIssue.summary, "No internet connection.")
    }

    func testIndexSearchBodyIndexesArticleWithoutExtractingMediaAndSkipsLinks() async throws {
        let root = try makeTempRoot("index-search")
        let cloud = root.appending(path: "REED")
        let deliveries = cloud.appending(path: "deliveries")
        try FileManager.default.createDirectory(at: deliveries, withIntermediateDirectories: true)

        let articlePackage = ImportPackage(
            material: Material(id: "article:media", kind: .article, title: "Media Article", sourceURL: URL(string: "https://example.com/media")!),
            sections: [],
            blocks: [],
            body: "![pic](images/big.png)\n\nA searchable paragraph about photons."
        )
        let imageURL = root.appending(path: "big.png")
        try Data("fake-png-bytes".utf8).write(to: imageURL)

        let archiveURL = deliveries.appending(path: "media.tar")
        try DeliveryArchive.write(articlePackage, files: [(path: "images/big.png", source: imageURL)], to: archiveURL)

        let libraryFile = LibraryFile(url: root.appending(path: "app"), cache: root.appending(path: "cache"))
        await libraryFile.useCloudFolder(cloud)
        let entry = ArticleEntry(articlePackage, delivery: "media.tar", deliveredAt: .now)

        try await libraryFile.indexSearchBody(of: entry)

        let hasSearchBody = await libraryFile.hasSearchBody("article:media")
        XCTAssertTrue(hasSearchBody)
        let isUnpacked = await libraryFile.isUnpacked(entry)
        XCTAssertFalse(isUnpacked)

        XCTAssertTrue(Material.Kind.article.hasSearchableBody)
        XCTAssertTrue(Material.Kind.book.hasSearchableBody)
        XCTAssertFalse(Material.Kind.link.hasSearchableBody)
        XCTAssertFalse(Material.Kind.hub.hasSearchableBody)
        XCTAssertFalse(Material.Kind.video.hasSearchableBody)
    }

    func testStateCacheReflectsNewEditedAndDeletedStateFiles() async throws {
        let root = try makeTempRoot("state-cache")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)

        let libraryFile = LibraryFile(url: root.appending(path: "app"), cache: root.appending(path: "cache"))
        await libraryFile.useCloudFolder(cloud)
        let store = PerArticleStateStore(cloudRoot: cloud)

        let initial = try await libraryFile.readPerArticleStatesAndCollections()
        XCTAssertTrue(initial.states.isEmpty)
        XCTAssertTrue(initial.collections.activeNames.isEmpty)

        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        try store.writeState(PerArticleState(itemID: "article:a", customTitle: "First", customTitleUpdatedAt: createdAt))
        var collections = CollectionsIndex()
        collections.upsert("Reading", at: createdAt)
        try store.writeCollections(collections)

        let afterAdd = try await libraryFile.readPerArticleStatesAndCollections()
        XCTAssertEqual(afterAdd.states["article:a"]?.customTitle, "First")
        XCTAssertEqual(afterAdd.collections.activeNames, ["Reading"])

        let unchanged = try await libraryFile.readPerArticleStatesAndCollections()
        XCTAssertEqual(unchanged.states["article:a"]?.customTitle, "First")

        let updatedAt = Date(timeIntervalSince1970: 1_700_000_100)
        try store.writeState(
            PerArticleState(itemID: "article:a", customTitle: "Updated Title", customTitleUpdatedAt: updatedAt)
        )
        collections.upsert("Papers", at: updatedAt)
        try store.writeCollections(collections)

        let afterEdit = try await libraryFile.readPerArticleStatesAndCollections()
        XCTAssertEqual(afterEdit.states["article:a"]?.customTitle, "Updated Title")
        XCTAssertEqual(afterEdit.collections.activeNames, ["Reading", "Papers"])

        store.removeState(for: "article:a")
        let afterDelete = try await libraryFile.readPerArticleStatesAndCollections()
        XCTAssertNil(afterDelete.states["article:a"])
    }

    func testMigrationAndBackfillWriteDeletedTombstones() throws {
        let root = try makeTempRoot("tombstone-backfill")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)

        let deletedID = "link:https://minjunes.ai/posts/sleep/index.html"
        let deletedDate = Date(timeIntervalSince1970: 1_700_000_000)
        var snapshot = LibrarySnapshot()
        snapshot.deletedAt[deletedID] = deletedDate

        let migrated = try PerArticleStateMigration.migrate(
            snapshot: snapshot,
            progress: ReadingProgress(),
            into: cloud,
            at: deletedDate
        )
        XCTAssertEqual(migrated.migratedItemCount, 1)

        let store = PerArticleStateStore(cloudRoot: cloud)
        XCTAssertEqual(try store.readState(for: deletedID)?.deletedAt, deletedDate)

        let secondDeletedID = "link:https://hazyresearch.stanford.edu/blog/2026-11-25-platos-key"
        snapshot.deletedAt[secondDeletedID] = deletedDate.addingTimeInterval(60)
        let written = try PerArticleStateMigration.backfillDeletedTombstones(from: snapshot, into: cloud)
        XCTAssertEqual(written, 1)
        XCTAssertEqual(try store.readState(for: secondDeletedID)?.deletedAt, deletedDate.addingTimeInterval(60))

        let repeated = try PerArticleStateMigration.backfillDeletedTombstones(from: snapshot, into: cloud)
        XCTAssertEqual(repeated, 0)
    }
}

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

    func testObservationDetectsSecondEditAndAtomicReplacementInsideItemDirectory() throws {
        let root = try makeTempRoot("nested-observer")
        let itemsDirectory = root.appending(path: "items", directoryHint: .isDirectory)
        let itemDirectory = itemsDirectory.appending(path: String(repeating: "a", count: 64), directoryHint: .isDirectory)
        let stateURL = itemDirectory.appending(path: "state.json")
        try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: true)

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
            wait(for: [event], timeout: 1.5)
        }

        let initialData = Data("{\"step\":1}".utf8)
        let secondEditData = Data("{\"step\":2,\"note\":\"edited\"}".utf8)
        let atomicData = Data("{\"step\":3,\"note\":\"atomic\"}".utf8)
        let coordinatedData = Data("{\"step\":4,\"note\":\"coordinated\"}".utf8)

        try expectChange("Initial write of items/<hash>/state.json") {
            try initialData.write(to: stateURL, options: [])
        }
        try expectChange("Second in-place edit of items/<hash>/state.json") {
            let handle = try FileHandle(forWritingTo: stateURL)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: secondEditData)
            try handle.close()
        }
        try expectChange("Atomic replacement of items/<hash>/state.json") {
            try atomicData.write(to: stateURL, options: .atomic)
        }
        try expectChange("Coordinated atomic replacement of items/<hash>/state.json") {
            try CoordinatedFileIO.writeAtomically(coordinatedData, to: stateURL)
        }

        let descriptorsBefore = openFileDescriptorCount()
        for index in 0 ..< 40 {
            let folderName = String(format: "%064x", index + 100)
            let nestedFolder = itemsDirectory.appending(path: folderName, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: nestedFolder, withIntermediateDirectories: true)
            try Data("{\"index\":\(index)}".utf8).write(to: nestedFolder.appending(path: "state.json"))
        }
        try expectChange("Write inside fortieth item directory") {
            let lastFolder = itemsDirectory.appending(path: String(format: "%064x", 139), directoryHint: .isDirectory)
            try Data("{\"index\":139,\"updated\":true}".utf8).write(to: lastFolder.appending(path: "state.json"))
        }
        let descriptorsAfter = openFileDescriptorCount()
        XCTAssertLessThan(
            descriptorsAfter - descriptorsBefore,
            8,
            "Observer must not open one file descriptor per material directory (delta=\(descriptorsAfter - descriptorsBefore))"
        )
    }

    func testStorageEventFilterClassifiesNestedAndTemporaryPaths() throws {
        let root = try makeTempRoot("event-filter")
        let filter = StorageEventFilter(root: root)
        let resolvedRoot = filter.rootPath
        let modifiedFlag = StorageEventFilter.changeFlags
        let historyFlag = StorageEventFilter.historyDoneFlag
        let rescanFlag = StorageEventFilter.rescanFlags

        XCTAssertTrue(filter.shouldNotify(path: "\(resolvedRoot)/items/abc/state.json", flags: modifiedFlag))
        XCTAssertTrue(filter.shouldNotify(path: "\(resolvedRoot)/items/abc/.state.json.icloud", flags: modifiedFlag))
        XCTAssertTrue(filter.shouldNotify(path: "\(resolvedRoot)/deliveries/abc.tar", flags: modifiedFlag))
        XCTAssertTrue(filter.shouldNotify(path: "\(resolvedRoot)/deliveries/.abc.tar.icloud", flags: modifiedFlag))
        XCTAssertTrue(filter.shouldNotify(path: "\(resolvedRoot)/originals/book.pdf", flags: modifiedFlag))
        XCTAssertTrue(filter.shouldNotify(path: "\(resolvedRoot)/collections.json", flags: modifiedFlag))
        XCTAssertTrue(filter.shouldNotify(path: "\(resolvedRoot)/.collections.json.icloud", flags: modifiedFlag))
        XCTAssertTrue(filter.shouldNotify(path: "\(resolvedRoot)/items/abc/state.json", flags: rescanFlag))

        XCTAssertFalse(filter.shouldNotify(path: "\(resolvedRoot)/items/abc/.state.json.1234.tmp", flags: modifiedFlag))
        XCTAssertFalse(filter.shouldNotify(path: "\(resolvedRoot)/items/abc/.dat.nosync123", flags: modifiedFlag))
        XCTAssertFalse(filter.shouldNotify(path: "\(resolvedRoot)/.DS_Store", flags: modifiedFlag))
        XCTAssertFalse(filter.shouldNotify(path: "\(resolvedRoot)/items/abc/state.json", flags: historyFlag))
        XCTAssertFalse(filter.shouldNotify(path: "\(resolvedRoot)/items/abc/state.json", flags: 0x00040000))
        XCTAssertFalse(filter.shouldNotify(path: "\(resolvedRoot)-sibling/items/abc/state.json", flags: modifiedFlag))
        XCTAssertFalse(filter.shouldNotify(path: "\(resolvedRoot)/notes/unrelated.txt", flags: modifiedFlag))
    }

    private func openFileDescriptorCount() -> Int {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd") else {
            return 0
        }
        return entries.count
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

    func testApplyReconcilesAlbumsAndPlacementsToAuthoritativeCollectionsIndex() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var snapshot = LibrarySnapshot()
        snapshot.albums = ["Keep", "Ghost", "Removed"]
        snapshot.placements["article:with-state"] = ["Keep", "Ghost"]
        snapshot.placements["article:without-state"] = ["Ghost"]

        var collections = CollectionsIndex()
        collections.upsert("Keep", at: now)
        collections.delete("Removed", at: now)

        let states: [String: PerArticleState] = [
            "article:with-state": PerArticleState(
                itemID: "article:with-state",
                collections: ["Keep", "Ghost"],
                collectionsUpdatedAt: now
            )
        ]

        let applied = PerArticleStateMigration.apply(
            states: states,
            collections: collections,
            to: snapshot,
            progress: ReadingProgress()
        )
        XCTAssertEqual(applied.snapshot.albums, ["Keep"])
        XCTAssertEqual(applied.snapshot.placements["article:with-state"], ["Keep"])
        XCTAssertEqual(applied.snapshot.placements["article:without-state"], [])
    }

    func testRestartDoesNotOverwriteSharedProgressInICloudState() async throws {
        let root = try makeTempRoot("restart-progress")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)

        let libraryFile = LibraryFile(url: root.appending(path: "app"), cache: root.appending(path: "cache"))
        await libraryFile.useCloudFolder(cloud)

        let store = PerArticleStateStore(cloudRoot: cloud)
        let itemID = "file:abc123"
        let savedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let savedPosition = ReadingPosition.piece(42)
        try store.writeState(
            PerArticleState(
                itemID: itemID,
                position: savedPosition,
                positionUpdatedAt: savedAt,
                progress: 0.58,
                readThrough: 40,
                readThroughUpdatedAt: savedAt,
                folded: [3, 7],
                foldedUpdatedAt: savedAt,
                readingLine: ReadingLine(piece: 41, fraction: 0.25),
                readingLineUpdatedAt: savedAt
            )
        )

        var progress = ReadingProgress()
        progress.positions[itemID] = savedPosition
        progress.readings[itemID] = MaterialReading(isRead: false, progress: 0.58)
        let restarted = progress.applying(.restart(itemID: itemID))

        try await libraryFile.persistProgress(
            restarted,
            changes: [itemID: [(.restart(itemID: itemID), savedAt.addingTimeInterval(600))]],
            snapshot: LibrarySnapshot()
        )

        let afterRestart = try XCTUnwrap(try store.readState(for: itemID))
        XCTAssertEqual(afterRestart.position, savedPosition)
        XCTAssertEqual(afterRestart.progress, 0.58)
        XCTAssertEqual(afterRestart.positionUpdatedAt, savedAt)
        XCTAssertEqual(afterRestart.readThrough, 40)
        XCTAssertEqual(afterRestart.readingLine, ReadingLine(piece: 41, fraction: 0.25))
        XCTAssertEqual(afterRestart.folded, [3, 7])
    }

    func testDuplicateConflictFilesMergeAndCleanUp() throws {
        let root = try makeTempRoot("duplicate-conflicts")
        let cloud = root.appending(path: "REED")
        let store = PerArticleStateStore(cloudRoot: cloud)
        let itemID = "article:conflict"
        let folder = store.itemFolder(for: itemID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let later = Date(timeIntervalSince1970: 1_700_000_500)
        let primaryURL = store.stateFileURL(for: itemID)
        let copyURL = folder.appending(path: "state 2.json")
        let parenCopyURL = folder.appending(path: "state (3).json")

        let encoder = JSONEncoder()
        try encoder.encode(PerArticleState(itemID: itemID, position: .piece(10), positionUpdatedAt: earlier, progress: 0.2))
            .write(to: primaryURL)
        try encoder.encode(PerArticleState(itemID: itemID, position: .piece(40), positionUpdatedAt: later, progress: 0.8))
            .write(to: copyURL)
        try encoder.encode(PerArticleState(itemID: itemID, isRead: true, isReadUpdatedAt: later))
            .write(to: parenCopyURL)

        let merged = try XCTUnwrap(try store.readState(for: itemID))
        XCTAssertEqual(merged.position, .piece(40))
        XCTAssertEqual(merged.progress, 0.8)
        XCTAssertTrue(merged.isRead)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copyURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: parenCopyURL.path))

        var primaryCols = CollectionsIndex()
        primaryCols.upsert("Alpha", at: earlier)
        var duplicateCols = CollectionsIndex()
        duplicateCols.upsert("Beta", at: later)
        let dupColsURL = cloud.appending(path: "collections 2.json")
        try encoder.encode(primaryCols).write(to: store.collectionsFileURL)
        try encoder.encode(duplicateCols).write(to: dupColsURL)

        let mergedCols = try store.readCollections()
        XCTAssertEqual(Set(mergedCols.activeNames), Set(["Alpha", "Beta"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dupColsURL.path))
    }

    func testItemFolderPublishesReadsAndDetectsChangesWithoutTarCache() async throws {
        let root = try makeTempRoot("item-folders")
        let cloud = root.appending(path: "REED")
        let libraryFile = LibraryFile(url: root.appending(path: "app"), cache: root.appending(path: "cache"))
        await libraryFile.useCloudFolder(cloud)

        let article = ImportPackage(
            material: Material(
                id: "article:folder",
                kind: .article,
                title: "Folder Story",
                sourceURL: URL(string: "https://example.com/folder-story")!
            ),
            sections: [],
            blocks: [],
            body: "Plain folder storage body."
        )
        let archiveURL = root.appending(path: "incoming.tar")
        try DeliveryArchive.write(article, files: [], to: archiveURL)

        let published = try await libraryFile.storeArticle(archive: archiveURL, into: LibrarySnapshot())
        XCTAssertEqual(published.itemID, "article:folder")

        let packageURL = PerArticleStateStore(cloudRoot: cloud).packageFileURL(for: "article:folder")
        XCTAssertTrue(FileManager.default.fileExists(atPath: packageURL.path))

        let entry = try XCTUnwrap(published.snapshot.articles.first)
        let opened = try await libraryFile.openCloudArticle(entry)
        XCTAssertEqual(opened.material.title, "Folder Story")
        XCTAssertEqual(opened.body, "Plain folder storage body.")
        let isUnpackedInCache = await libraryFile.isUnpacked(entry)
        XCTAssertFalse(isUnpackedInCache)

        let initialScan = try await libraryFile.changedItemFolders(in: published.snapshot)
        XCTAssertTrue(initialScan.changed.isEmpty)
        XCTAssertTrue(initialScan.presentFolderNames.contains(PerArticleStateStore.folderName(for: "article:folder")))

        let emptyScan = try await libraryFile.changedItemFolders(in: LibrarySnapshot())
        XCTAssertEqual(emptyScan.changed, [packageURL])
    }
}

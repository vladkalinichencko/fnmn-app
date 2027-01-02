import REEDCore
import XCTest
@testable import REED

@MainActor
final class LibraryImporterTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let cloud: URL
        let file: LibraryFile
    }

    private func makeFixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "import-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        let file = LibraryFile(url: root.appending(path: "app"), cache: root.appending(path: "cache"))
        await file.useCloudFolder(cloud)
        return Fixture(root: root, cloud: cloud, file: file)
    }

    private func link(_ value: String) throws -> URL {
        try XCTUnwrap(URL(string: value))
    }

    func testALinkKeptAsItIsBecomesADelivery() async throws {
        let fixture = try await makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
        }

        let importer = LibraryImporter(file: fixture.file)
        let prepared = try await importer.preparePlaceholder(for: .web(try link("https://dl.acm.org/doi/1")))
        let stored = try await importer.storePlaceholder(prepared.package, original: prepared.original, into: LibrarySnapshot())

        XCTAssertEqual(stored.snapshot.articles.count, 1)
        XCTAssertNotNil(stored.snapshot.articles.first?.delivery)
        let reloaded = try await fixture.file.load().catalog
        XCTAssertEqual(reloaded.articles.count, 1)
    }

    func testAnotherDeviceReadsTheDeliveryFromTheFolder() async throws {
        let fixture = try await makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
        }

        let first = LibraryImporter(file: fixture.file)
        let prepared = try await first.preparePlaceholder(for: .web(try link("https://dl.acm.org/doi/2")))
        let written = try await first.storePlaceholder(prepared.package, original: prepared.original, into: LibrarySnapshot())
        XCTAssertEqual(written.snapshot.articles.count, 1)

        let other = LibraryFile(url: fixture.root.appending(path: "other"), cache: fixture.root.appending(path: "cache"))
        await other.useCloudFolder(fixture.cloud)
        let second = LibraryImporter(file: other, storagePort: DevFolderStorage(platform: .mac, overrideRoot: fixture.cloud))
        let scan = try await second.scanChangedItems(in: fixture.cloud, snapshot: LibrarySnapshot())
        var batch: [PreparedDelivery] = []
        for url in scan.changed {
            batch.append(try await second.prepareItemFolder(url))
        }
        let readSnapshot = try await second.applyPreparedBatch(batch, into: LibrarySnapshot())
        XCTAssertEqual(readSnapshot.articles.count, 1)
    }

    func testAKeptFileIsKnownByItsBytes() async throws {
        let fixture = try await makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
        }

        let picked = fixture.root.appending(path: "note.md")
        try Data("# Title\n\nA paragraph.".utf8).write(to: picked)
        let importer = LibraryImporter(file: fixture.file)
        let prepared = try await importer.preparePlaceholder(for: .file(picked))
        let stored = try await importer.storePlaceholder(prepared.package, original: prepared.original, into: LibrarySnapshot())
        XCTAssertEqual(stored.snapshot.articles.count, 1)
        XCTAssertEqual(stored.snapshot.articles.first?.material.id, stored.itemID)
    }

    func testEveryUnreadableDeliveryIsNamed() async throws {
        let fixture = try await makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let deliveries = fixture.cloud.appending(path: "deliveries")
        try FileManager.default.createDirectory(at: deliveries, withIntermediateDirectories: true)
        try Data("not a tar".utf8).write(to: deliveries.appending(path: "a.tar"))
        try Data("still not a tar".utf8).write(to: deliveries.appending(path: "b.tar"))
        do {
            _ = try await LibraryImporter(
                file: fixture.file,
                storagePort: DevFolderStorage(platform: .mac, overrideRoot: fixture.cloud)
            ).readChangedDeliveries(
                in: fixture.cloud,
                snapshot: LibrarySnapshot()
            )
            XCTFail("two unreadable deliveries must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("a.tar"))
            XCTAssertTrue(error.localizedDescription.contains("b.tar"))
        }
    }

    func testTheStagedImportIsPublishedBeforeItFinishes() async throws {
        let fixture = try await makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let archives = try makeDeliveries(in: fixture.cloud, count: 5)
        let importer = LibraryImporter(file: fixture.file)
        let target = LibraryDeliveries(file: fixture.file, snapshot: LibrarySnapshot(), onStep: { _ in })

        let changed = try await target.changed(archives)
        var snapshot = LibrarySnapshot()
        var publishedCounts: [Int] = []
        var batch: [PreparedDelivery] = []
        for (index, archive) in changed.enumerated() {
            try await target.add(archive, index: index, total: changed.count)
            batch.append(target.prepared[index])
            if batch.count >= 2 {
                snapshot = try await importer.applyPreparedBatch(batch, into: snapshot)
                publishedCounts.append(snapshot.articles.count)
                batch = []
            }
        }

        XCTAssertEqual(snapshot.articles.count, 4)
        if !batch.isEmpty {
            snapshot = try await importer.applyPreparedBatch(batch, into: snapshot)
            publishedCounts.append(snapshot.articles.count)
        }
        XCTAssertEqual(snapshot.articles.count, 5)
        XCTAssertEqual(publishedCounts, [2, 4, 5])
    }

    func testAnAnnotationMadeDuringAStagedImportSurvivesTheCheckpoint() async throws {
        let fixture = try await makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let archives = try makeDeliveries(in: fixture.cloud, count: 2)
        let importer = LibraryImporter(file: fixture.file)
        let target = LibraryDeliveries(file: fixture.file, snapshot: LibrarySnapshot(), onStep: { _ in })
        let changed = try await target.changed(archives)
        try await target.add(changed[0], index: 0, total: changed.count)

        var snapshot = LibrarySnapshot()
        let annotation = AnnotationTarget(materialID: "article:concurrent", piece: 0, text: "Keep me")
        snapshot = try snapshot.applying(.mark(.highlight, annotation))

        try await target.add(changed[1], index: 1, total: changed.count)
        snapshot = try await importer.applyPreparedBatch(target.prepared, into: snapshot)

        XCTAssertEqual(snapshot.annotations.map(\.materialID), ["article:concurrent"])
    }

    func testAnInterruptedImportResumesAtTheLastCheckpoint() async throws {
        let fixture = try await makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let archives = try makeDeliveries(in: fixture.cloud, count: 5)
        let importer = LibraryImporter(file: fixture.file)
        let target = LibraryDeliveries(file: fixture.file, snapshot: LibrarySnapshot(), onStep: { _ in })

        let changed = try await target.changed(archives)
        var snapshot = LibrarySnapshot()
        for (index, archive) in changed.prefix(2).enumerated() {
            try await target.add(archive, index: index, total: changed.count)
        }
        snapshot = try await importer.applyPreparedBatch(target.prepared, into: snapshot)
        XCTAssertEqual(snapshot.articles.count, 2)

        let restarted = LibraryDeliveries(file: fixture.file, snapshot: snapshot, onStep: { _ in })
        let remaining = try await restarted.changed(archives)
        XCTAssertEqual(remaining, Array(archives.suffix(3)))
        for (index, archive) in remaining.enumerated() {
            try await restarted.add(archive, index: index, total: remaining.count)
        }
        snapshot = try await importer.applyPreparedBatch(restarted.prepared, into: snapshot)
        XCTAssertEqual(snapshot.articles.count, 5)
    }

    private func makeDeliveries(in cloud: URL, count: Int) throws -> [URL] {
        let deliveries = cloud.appending(path: "deliveries")
        try FileManager.default.createDirectory(at: deliveries, withIntermediateDirectories: true)
        return try (0..<count).map { index in
            let archive = deliveries.appending(path: "delivery-\(index).tar")
            try DeliveryArchive.write(ImportPackage.link(try link("https://example.com/\(index)")), files: [], to: archive)
            return archive
        }
    }

    func testAPendingDeliveryIsNamedAndReadByTheNextSync() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pending-\(UUID().uuidString)")
        let deliveries = root.appending(path: "deliveries")
        try FileManager.default.createDirectory(at: deliveries, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let archive = deliveries.appending(path: "article.tar")
        try Data("delivery".utf8).write(to: archive)
        let target = PendingTarget()

        let waiting = await DeliverySync.run(target, in: root) { _ in
            throw CloudFolderError.notDownloaded(count: 1)
        }

        XCTAssertEqual(waiting.pending, [archive])
        XCTAssertTrue(target.added.isEmpty)
        let finished = await DeliverySync.run(target, in: root) { _ in }
        XCTAssertTrue(finished.pending.isEmpty)
        XCTAssertEqual(target.added, [archive])
    }

    func testTheDefaultSyncDoesNotWaitForAnICloudDelivery() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pending-\(UUID().uuidString)")
        let deliveries = root.appending(path: "deliveries")
        try FileManager.default.createDirectory(at: deliveries, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let archive = deliveries.appending(path: "article.tar")
        try Data("placeholder".utf8).write(to: deliveries.appending(path: ".article.tar.icloud"))
        let target = PendingTarget()
        let clock = ContinuousClock()
        let started = clock.now

        let result = await DeliverySync.run(target, in: root)

        XCTAssertLessThan(clock.now - started, .seconds(10))
        XCTAssertTrue(target.added.isEmpty)
        XCTAssertEqual(result.pending, [archive])
        XCTAssertTrue(result.failures.isEmpty)
    }

    @MainActor
    private final class PendingTarget: DeliveryTarget {
        let subfolder = "deliveries"
        private(set) var added: [URL] = []

        func changed(_ archives: [URL]) async throws -> [URL] {
            archives
        }

        func add(_ archive: URL, index: Int, total: Int) async throws {
            added.append(archive)
        }

        func finish(_ archives: [URL]) async throws {
        }
    }

    func testLibraryDeliveriesParsesEachArchiveOnlyOnce() async throws {
        let fixture = try await makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let archives = try makeDeliveries(in: fixture.cloud, count: 1)
        let importer = LibraryImporter(file: fixture.file)
        let target = LibraryDeliveries(file: fixture.file, snapshot: LibrarySnapshot(), onStep: { _ in })

        let changed = try await target.changed(archives)
        XCTAssertEqual(changed.count, 1)
        try await target.add(changed[0], index: 0, total: 1)

        try FileManager.default.removeItem(at: changed[0])

        let snapshot = try await importer.applyPreparedBatch(target.prepared, into: LibrarySnapshot())
        XCTAssertEqual(snapshot.articles.count, 1)
    }

    func testDeliverySyncCancellationDoesNotReportFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "cancel-\(UUID().uuidString)")
        let deliveries = root.appending(path: "deliveries")
        try FileManager.default.createDirectory(at: deliveries, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let archive = deliveries.appending(path: "article.tar")
        try Data("delivery".utf8).write(to: archive)
        let target = PendingTarget()

        let task = Task { @MainActor in
            await DeliverySync.run(target, in: root) { _ in
                throw CancellationError()
            }
        }
        let result = await task.value

        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertTrue(target.added.isEmpty)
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

    private final class FailingAdoptStorage: LibraryStoragePort, @unchecked Sendable {
        var requiresUserFolderSelection: Bool {
            true
        }

        func resolveRootURL() -> URL? {
            nil
        }

        func adoptFolder(_ url: URL) throws -> URL {
            throw CocoaError(.fileReadNoPermission)
        }

        func enumerateEntries(in subfolder: String?) async throws -> [StorageEntry] {
            []
        }

        func requestDownload(of url: URL) async throws {
        }

        func startObservingChanges(onChange: @escaping @Sendable () -> Void) -> StorageObservation {
            StorageObservation(onCancel: {})
        }

        func stopAccessingActiveRoot() {
        }
    }

    func testLibraryImporterReleasesSecurityScopeOnReplaceAndOnError() async throws {
        let fixture = try await makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let first = fixture.root.appending(path: "First", directoryHint: .isDirectory)
        let second = fixture.root.appending(path: "Second", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)

        let spy = ScopeSpy()
        let importer = LibraryImporter(
            file: fixture.file,
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: first, scopeController: spy)
        )
        try await importer.adopt(first)
        try await importer.adopt(second)
        XCTAssertEqual(spy.stopped, [first])

        importer.releaseScopedAccess()
        XCTAssertEqual(spy.stopped, [first, second])

        XCTAssertEqual(spy.started, [first, second])
        let failingImporter = LibraryImporter(
            file: fixture.file,
            storagePort: FailingAdoptStorage()
        )
        do {
            try await failingImporter.adopt(first)
            XCTFail("expected adoptFolder failure")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoPermission)
        }
    }
}

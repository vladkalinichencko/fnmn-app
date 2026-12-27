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

    private final class Published {
        var snapshot = LibrarySnapshot()
        var write: LibraryImporter.Write {
            { [self] _, next in snapshot = try await next(snapshot) }
        }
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
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let published = Published()
        let importer = LibraryImporter(file: fixture.file)
        try await importer.storePlaceholder(for: .web(try link("https://dl.acm.org/doi/1")), write: published.write)

        XCTAssertEqual(published.snapshot.articles.count, 1)
        XCTAssertNotNil(published.snapshot.articles.first?.delivery)
        let reloaded = try await fixture.file.load().catalog
        XCTAssertEqual(reloaded.articles.count, 1)
    }

    func testAnotherDeviceReadsTheDeliveryFromTheFolder() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let written = Published()
        let first = LibraryImporter(file: fixture.file)
        try await first.storePlaceholder(for: .web(try link("https://dl.acm.org/doi/2")), write: written.write)
        XCTAssertEqual(written.snapshot.articles.count, 1)

        let read = Published()
        let other = LibraryFile(url: fixture.root.appending(path: "other"), cache: fixture.root.appending(path: "cache"))
        await other.useCloudFolder(fixture.cloud)
        let second = LibraryImporter(file: other, storagePort: DevFolderStorage(platform: .mac, overrideRoot: fixture.cloud))
        try await second.readChangedItemFolders(in: fixture.cloud, currentSnapshot: { read.snapshot }, write: read.write)
        XCTAssertEqual(read.snapshot.articles.count, 1)
    }

    func testAKeptFileIsKnownByItsBytes() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let picked = fixture.root.appending(path: "note.md")
        try Data("# Title\n\nA paragraph.".utf8).write(to: picked)
        let published = Published()
        let importer = LibraryImporter(file: fixture.file)
        let materialID = try await importer.storePlaceholder(for: .file(picked), write: published.write)
        XCTAssertEqual(published.snapshot.articles.count, 1)
        XCTAssertEqual(published.snapshot.articles.first?.material.id, materialID)
    }

    func testEveryUnreadableDeliveryIsNamed() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let deliveries = fixture.cloud.appending(path: "deliveries")
        try FileManager.default.createDirectory(at: deliveries, withIntermediateDirectories: true)
        try Data("not a tar".utf8).write(to: deliveries.appending(path: "a.tar"))
        try Data("still not a tar".utf8).write(to: deliveries.appending(path: "b.tar"))
        let published = Published()
        do {
            try await LibraryImporter(
                file: fixture.file,
                storagePort: DevFolderStorage(platform: .mac, overrideRoot: fixture.cloud)
            ).readChangedDeliveries(
                in: fixture.cloud,
                currentSnapshot: { published.snapshot },
                write: published.write
            )
            XCTFail("two unreadable deliveries must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("a.tar"))
            XCTAssertTrue(error.localizedDescription.contains("b.tar"))
        }
    }

    func testTheStagedImportIsPublishedBeforeItFinishes() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let archives = try makeDeliveries(in: fixture.cloud, count: 5)
        let published = Published()
        var publishedCounts: [Int] = []
        let write: LibraryImporter.Write = { saving, next in
            published.snapshot = try await next(published.snapshot)
            if saving {
                publishedCounts.append(published.snapshot.articles.count)
            }
        }
        let target = LibraryDeliveries(
            file: fixture.file,
            currentSnapshot: { published.snapshot },
            write: write,
            onStep: { _ in },
            checkpointEvery: 2
        )

        let changed = try await target.changed(archives)
        for (index, archive) in changed.enumerated() {
            try await target.add(archive, index: index, total: changed.count)
        }

        XCTAssertEqual(published.snapshot.articles.count, 4)
        try await target.finish(changed)
        XCTAssertEqual(published.snapshot.articles.count, 5)
        XCTAssertEqual(publishedCounts, [2, 4, 5])
    }

    func testAnAnnotationMadeDuringAStagedImportSurvivesTheCheckpoint() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let archives = try makeDeliveries(in: fixture.cloud, count: 2)
        let published = Published()
        let write: LibraryImporter.Write = { _, next in
            published.snapshot = try await next(published.snapshot)
        }
        let target = LibraryDeliveries(
            file: fixture.file,
            currentSnapshot: { published.snapshot },
            write: write,
            onStep: { _ in },
            checkpointEvery: 2
        )
        let changed = try await target.changed(archives)
        try await target.add(changed[0], index: 0, total: changed.count)
        let annotation = AnnotationTarget(materialID: "article:concurrent", piece: 0, text: "Keep me")
        try await write(true) { snapshot in
            try snapshot.applying(.mark(.highlight, annotation))
        }

        try await target.add(changed[1], index: 1, total: changed.count)

        XCTAssertEqual(published.snapshot.annotations.map(\.materialID), ["article:concurrent"])
    }

    func testAnInterruptedImportResumesAtTheLastCheckpoint() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let archives = try makeDeliveries(in: fixture.cloud, count: 5)
        let published = Published()
        let write: LibraryImporter.Write = { _, next in
            published.snapshot = try await next(published.snapshot)
        }
        let target = LibraryDeliveries(
            file: fixture.file,
            currentSnapshot: { published.snapshot },
            write: write,
            onStep: { _ in },
            checkpointEvery: 2
        )

        let changed = try await target.changed(archives)
        for (index, archive) in changed.prefix(3).enumerated() {
            try await target.add(archive, index: index, total: changed.count)
        }
        XCTAssertEqual(published.snapshot.articles.count, 2)

        let restarted = LibraryDeliveries(
            file: fixture.file,
            currentSnapshot: { published.snapshot },
            write: write,
            onStep: { _ in },
            checkpointEvery: 2
        )
        let remaining = try await restarted.changed(archives)
        XCTAssertEqual(remaining, Array(archives.suffix(3)))
        for (index, archive) in remaining.enumerated() {
            try await restarted.add(archive, index: index, total: remaining.count)
        }
        try await restarted.finish(remaining)
        XCTAssertEqual(published.snapshot.articles.count, 5)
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
        defer { try? FileManager.default.removeItem(at: root) }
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
        defer { try? FileManager.default.removeItem(at: root) }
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
        let published = Published()
        let target = LibraryDeliveries(
            file: fixture.file,
            currentSnapshot: { published.snapshot },
            write: published.write,
            onStep: { _ in },
            checkpointEvery: 10
        )

        let changed = try await target.changed(archives)
        XCTAssertEqual(changed.count, 1)
        try await target.add(changed[0], index: 0, total: 1)

        try FileManager.default.removeItem(at: changed[0])

        try await target.finish(changed)
        XCTAssertEqual(published.snapshot.articles.count, 1)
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

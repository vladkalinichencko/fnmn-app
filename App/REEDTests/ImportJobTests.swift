import REEDCore
import XCTest
@testable import REED

@MainActor
final class ImportJobTests: XCTestCase {
    private let id = UUID()
    private let url = URL(string: "https://example.com/a")!

    private final class FakeConnectionStorage: ServerConnectionStorage {
        var stored: ServerConnection?

        func load() -> ServerConnection? {
            stored
        }

        func save(_ connection: ServerConnection) throws {
            stored = connection
        }
    }

    @MainActor
    private final class FakeServerPort: ServerPort {
        var startJobCalls = 0
        var retryCaptionsCalls = 0
        var jobLookupIDs: [String] = []
        var forgottenIDs: [String] = []
        var startJobReply: ServerJob = ServerJob(id: "srv-1", phase: .running, stage: "fetchingPage", done: nil, total: nil, error: nil)
        var activeJobReplies: [ServerJob] = []
        var jobReplies: [Result<ServerJob, Error>] = []
        var deliveryURLToReturn: URL?
        var beforeDelivery: (() async -> Void)?

        func check(connection: ServerConnection) async throws {
        }

        func activeJobs(connection: ServerConnection) async throws -> [ServerJob] {
            activeJobReplies
        }

        func startJob(url: URL, connection: ServerConnection) async throws -> ServerJob {
            startJobCalls += 1
            return startJobReply
        }

        func startFileJob(
            file: URL,
            connection: ServerConnection,
            onStep: @escaping @MainActor (ImportStep) -> Void
        ) async throws -> ServerJob {
            startJobCalls += 1
            return startJobReply
        }

        func job(_ id: String, connection: ServerConnection) async throws -> ServerJob {
            jobLookupIDs.append(id)
            if jobReplies.isEmpty {
                return ServerJob(id: id, phase: .done, stage: nil, done: nil, total: nil, error: nil)
            }
            return try jobReplies.removeFirst().get()
        }

        func delivery(
            of id: String,
            connection: ServerConnection,
            onStep: @escaping @MainActor (ImportStep) -> Void
        ) async throws -> URL {
            await beforeDelivery?()
            try Task.checkCancellation()
            let tempCopy = FileManager.default.temporaryDirectory.appending(path: "delivery-\(UUID().uuidString).tar")
            if let source = deliveryURLToReturn {
                try FileManager.default.copyItem(at: source, to: tempCopy)
            }
            return tempCopy
        }

        func startVideoDownload(url: URL, connection: ServerConnection) async throws -> ServerJob {
            startJobCalls += 1
            return startJobReply
        }

        func videoFile(
            of id: String,
            connection: ServerConnection,
            onStep: @escaping @MainActor (ImportStep) -> Void
        ) async throws -> URL {
            FileManager.default.temporaryDirectory.appending(path: "video-\(UUID().uuidString).mp4")
        }

        func forget(_ id: String, connection: ServerConnection) async throws {
            forgottenIDs.append(id)
        }

        func retryCaptions(for url: URL, connection: ServerConnection) async throws -> ServerJob {
            retryCaptionsCalls += 1
            return startJobReply
        }

        func startNarration(
            itemID: String,
            title: String,
            blocks: [NarrationBlock],
            voice: String?,
            connection: ServerConnection
        ) async throws -> String {
            "nar-1"
        }

        func narrationAudio(jobID: String, connection: ServerConnection) async throws -> Data {
            Data()
        }

        func narrationTimeline(jobID: String, connection: ServerConnection) async throws -> NarrationTimeline {
            NarrationTimeline(itemID: "x", model: "m", duration: 1, format: "m4a", segments: [])
        }

        func narrationStatus(connection: ServerConnection) async throws -> NarrationStatus {
            NarrationStatus(available: true)
        }
    }

    func testALinkStartsOnATileAndMovesToItsCard() {
        var jobs = importReduce([], .submit(.link(url), id: id))
        XCTAssertEqual(jobs.first?.phase, .preparing(.sending, on: .tile, serverJobID: nil))
        XCTAssertNil(jobs.first?.itemID)

        jobs = importReduce(jobs, .placed(id, itemID: "link:x"))
        XCTAssertEqual(jobs.first?.phase, .preparing(.sending, on: .card("link:x"), serverJobID: nil))
        XCTAssertEqual(jobs.first?.itemID, "link:x")
    }

    func testAJobThatFailedCannotBePlacedOnACard() {
        var jobs = importReduce([], .submit(.link(url), id: id))
        jobs = importReduce(jobs, .failed(id, "no server"))
        XCTAssertEqual(jobs.first?.phase, .failed("no server", on: .tile))

        jobs = importReduce(jobs, .placed(id, itemID: "link:x"))
        XCTAssertEqual(jobs.first?.phase, .failed("no server", on: .tile))
        XCTAssertNil(jobs.first?.itemID)
    }

    func testRetryKeepsThePlaceAndPreservesKnownServerJobID() {
        var jobs = importReduce([], .submit(.link(url), id: id))
        jobs = importReduce(jobs, .placed(id, itemID: "link:x"))
        jobs = importReduce(jobs, .assignedServerJob(id, serverJobID: "srv-42"))
        jobs = importReduce(jobs, .failed(id, "timed out"))
        XCTAssertEqual(jobs.first?.serverJobID, "srv-42")

        jobs = importReduce(jobs, .retry(id))
        XCTAssertEqual(jobs.first?.phase, .preparing(.resuming, on: .card("link:x"), serverJobID: "srv-42"))
        XCTAssertEqual(jobs.first?.serverJobID, "srv-42")
    }

    func testRetryOfAnAttachedPageCanRestartItsOriginalOperation() {
        for kind in ["import", "captions"] {
            let remote = ServerJob(
                id: "failed",
                phase: .failed,
                stage: nil,
                done: nil,
                total: nil,
                error: "Unavailable",
                kind: kind,
                url: url.absoluteString
            )
            let jobs = importReduce([], .attach(remote, itemID: "page", id: id))
            let retry = importReduce(jobs, .retry(id)).first
            let expected: ImportJob.Input = kind == "captions"
                ? .retryCaptions(itemID: "page", url: url)
                : .refresh(itemID: "page", url: url)
            XCTAssertEqual(retry?.input, expected)
            XCTAssertEqual(retry?.serverJobID, remote.id)
        }
    }

    func testStopWaitingPreservesServerJobIDAndCanResume() {
        var jobs = importReduce([], .submit(.link(url), id: id))
        jobs = importReduce(jobs, .placed(id, itemID: "link:x"))
        jobs = importReduce(jobs, .assignedServerJob(id, serverJobID: "srv-99"))
        jobs = importReduce(jobs, .stopWaiting(id))
        XCTAssertEqual(jobs.first?.phase, .stopped(on: .card("link:x"), serverJobID: "srv-99"))
        XCTAssertEqual(jobs.first?.serverJobID, "srv-99")

        jobs = importReduce(jobs, .retry(id))
        XCTAssertEqual(jobs.first?.phase, .preparing(.resuming, on: .card("link:x"), serverJobID: "srv-99"))
    }

    func testFinishedRemovesOnlyAJobStillPreparing() {
        var jobs = importReduce([], .submit(.link(url), id: id))
        jobs = importReduce(jobs, .failed(id, "no server"))
        XCTAssertEqual(importReduce(jobs, .finished(id)).count, 1)

        let preparing = importReduce([], .submit(.link(url), id: id))
        XCTAssertTrue(importReduce(preparing, .finished(id)).isEmpty)
    }

    func testProgressKeepsThePlaceAndServerJobID() {
        var jobs = importReduce([], .submit(.link(url), id: id))
        jobs = importReduce(jobs, .placed(id, itemID: "link:x"))
        jobs = importReduce(jobs, .assignedServerJob(id, serverJobID: "srv-7"))
        jobs = importReduce(jobs, .progressed(id, .saving))
        XCTAssertEqual(jobs.first?.phase, .preparing(.saving, on: .card("link:x"), serverJobID: "srv-7"))
    }

    func testAVideoIsOnItsCardFromTheStart() {
        let video = importReduce([], .submit(.videoFile(itemID: "video:1", url: url), id: id))
        XCTAssertEqual(video.first?.phase, .preparing(.sending, on: .card("video:1"), serverJobID: nil))
    }

    func testARefreshAndCaptionRetryStartOnTheirCard() {
        let refresh = importReduce([], .submit(.refresh(itemID: "youtube:1", url: url), id: id))
        XCTAssertEqual(refresh.first?.phase, .preparing(.sending, on: .card("youtube:1"), serverJobID: nil))
        XCTAssertEqual(refresh.first?.itemID, "youtube:1")

        let captions = importReduce([], .submit(.retryCaptions(itemID: "youtube:1", url: url), id: id))
        XCTAssertEqual(captions.first?.phase, .preparing(.fetchingCaptions, on: .card("youtube:1"), serverJobID: nil))
        XCTAssertEqual(captions.first?.itemID, "youtube:1")
    }

    func testDeletingTheCardStopsTheJob() {
        var jobs = importReduce([], .submit(.link(url), id: id))
        jobs = importReduce(jobs, .placed(id, itemID: "link:x"))
        XCTAssertTrue(importReduce(jobs, .deleted(itemID: "link:x")).isEmpty)
    }

    func testFailedPlaceholderWritesLeaveOneRetryAndNoServerWork() async throws {
        for blockedDirectory in ["deliveries", "originals"] {
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            let cloud = root.appending(path: "REED")
            try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
            defer {
                try? FileManager.default.removeItem(at: root)
            }
            let port = FakeServerPort()
            let storage = FakeConnectionStorage()
            storage.stored = try ServerConnection(address: url.absoluteString, token: "token")
            let library = LibraryModel(
                storageURL: root.appending(path: "app"),
                cacheURL: root.appending(path: "cache"),
                storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
            )
            await library.load()
            let imports = ImportJobs(library: library, server: ServerLink(port: port, storage: storage))
            let file = root.appending(path: "book.pdf")
            try Data("%PDF-test".utf8).write(to: file)
            let materialID = try ImportPackage.file(file).material.id
            let package = ImportPackage(
                material: Material(id: materialID, kind: .article, title: "Book", sourceURL: nil),
                sections: [],
                blocks: [],
                body: "Ready to read."
            )
            let archive = root.appending(path: "book.tar")
            try DeliveryArchive.write(package, files: [], to: archive)
            port.deliveryURLToReturn = archive
            let blocked = cloud.appending(component: blockedDirectory, directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: blocked.path) {
                try FileManager.default.moveItem(at: blocked, to: root.appending(path: "previous"))
            }
            try Data().write(to: blocked)
            imports.send(.submit(.file(file), id: id))
            try await waitUntil {
                imports.jobs.first?.issue != nil
            }
            XCTAssertEqual(port.startJobCalls, 0)
            XCTAssertEqual(InProgressFilter.visibleJobs(from: imports.jobs).map(\.id), [id])
            XCTAssertNil(library.queries.item(materialID))
            try FileManager.default.moveItem(at: blocked, to: root.appending(path: "obstacle"))
            imports.send(.retry(id))
            try await waitUntil {
                imports.jobs.isEmpty
            }
            XCTAssertEqual(port.startJobCalls, 1)
            XCTAssertEqual(library.snapshot.articles.count, 1)
            let opened = try await library.article(materialID)
            XCTAssertEqual(opened.body, package.body)
            let original = try XCTUnwrap(library.originalFile(materialID))
            XCTAssertEqual(try Data(contentsOf: original), try Data(contentsOf: file))

            let copy = root.appending(path: "Book Copy.pdf")
            try FileManager.default.copyItem(at: file, to: copy)
            imports.send(.submit(.file(copy), id: UUID()))
            try await waitUntil {
                imports.jobs.first?.isPreparing != true
            }
            XCTAssertEqual(imports.jobs.first?.duplicateItemID, materialID)
            XCTAssertEqual(port.startJobCalls, 1)
            let reopened = try await library.article(materialID)
            XCTAssertEqual(reopened.body, package.body)
        }
    }

    func testRetryResumesKnownServerJobInsteadOfResubmittingAndCapturesWarnings() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "import-resume-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let articlePackage = ImportPackage(
            material: Material(id: "article:resumed", kind: .article, title: "Resumed", sourceURL: url),
            sections: [],
            blocks: [],
            body: "Full article content."
        )
        let archiveURL = root.appending(path: "resumed.tar")
        try DeliveryArchive.write(articlePackage, files: [], to: archiveURL)

        let fakePort = FakeServerPort()
        fakePort.startJobReply = ServerJob(id: "srv-resume", phase: .running, stage: "ocr", done: nil, total: nil, error: nil)
        fakePort.jobReplies = [
            .failure(ServerError.timedOut),
            .failure(ServerError.timedOut),
            .success(
                ServerJob(
                    id: "srv-resume",
                    phase: .done,
                    stage: nil,
                    done: nil,
                    total: nil,
                    error: nil,
                    warnings: [
                        ServerWarning(code: "x_media_unavailable", message: "Missing image", detail: "first.jpg"),
                        ServerWarning(code: "x_media_unavailable", message: "Missing image", detail: "second.jpg")
                    ]
                )
            )
        ]
        fakePort.deliveryURLToReturn = archiveURL

        let storage = FakeConnectionStorage()
        storage.stored = try ServerConnection(address: "https://server.example.com", token: "tok")
        let server = ServerLink(port: fakePort, storage: storage)
        let library = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await library.load()

        let imports = ImportJobs(library: library, server: server)
        let jobID = UUID()
        imports.send(.submit(.link(url), id: jobID))

        try await waitUntil {
            if case .failed = imports.jobs.first(where: { $0.id == jobID })?.phase {
                return true
            }
            return false
        }

        let failedJob = try XCTUnwrap(imports.jobs.first(where: { $0.id == jobID }))
        XCTAssertEqual(failedJob.serverJobID, "srv-resume")
        XCTAssertEqual(failedJob.issue?.code, "timeout")
        XCTAssertEqual(fakePort.startJobCalls, 1)
        XCTAssertTrue(fakePort.forgottenIDs.isEmpty)

        imports.send(.retry(jobID))
        try await waitUntil {
            imports.jobs.first?.issue?.code == "timeout" || imports.jobs.isEmpty
        }
        XCTAssertEqual(fakePort.startJobCalls, 1)
        XCTAssertTrue(fakePort.forgottenIDs.isEmpty)
        imports.send(.retry(jobID))
        try await waitUntil {
            imports.jobs.isEmpty
        }

        XCTAssertEqual(fakePort.startJobCalls, 1)
        XCTAssertEqual(fakePort.jobLookupIDs, ["srv-resume", "srv-resume", "srv-resume"])
        XCTAssertEqual(fakePort.forgottenIDs, ["srv-resume"])
        let warnings = try XCTUnwrap(imports.recentWarnings[articlePackage.material.id])
        XCTAssertEqual(warnings.map(\.detail), ["first.jpg", "second.jpg"])
        XCTAssertEqual(Set(warnings.map(\.summary)), ["Missing image"])
    }

    func testDuplicateURLSurfacesDuplicateNoticeWithoutSubmittingToServer() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "import-dup-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let existingPackage = ImportPackage(
            material: Material(id: "article:existing", kind: .article, title: "Existing", sourceURL: url),
            sections: [],
            blocks: [],
            body: "Already saved article."
        )
        let archiveURL = root.appending(path: "existing.tar")
        try DeliveryArchive.write(existingPackage, files: [], to: archiveURL)

        let fakePort = FakeServerPort()
        let storage = FakeConnectionStorage()
        storage.stored = try ServerConnection(address: "https://server.example.com", token: "tok")
        let server = ServerLink(port: fakePort, storage: storage)
        let library = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await library.load()
        try await library.store(archive: archiveURL)

        let imports = ImportJobs(library: library, server: server)
        let jobID = UUID()
        imports.send(.submit(.link(url), id: jobID))

        try await waitUntil {
            imports.jobs.first(where: { $0.id == jobID })?.duplicateItemID != nil
        }

        let dupJob = try XCTUnwrap(imports.jobs.first(where: { $0.id == jobID }))
        XCTAssertEqual(dupJob.duplicateItemID, "article:existing")
        let itemID = try XCTUnwrap(dupJob.duplicateItemID)
        XCTAssertEqual(library.snapshot.location(of: itemID), "Unsorted")
        await library.apply(.addToCollection("Research", itemIDs: [itemID]))
        await library.apply(.addToCollection("Theory", itemIDs: [itemID]))
        let secondID = UUID()
        imports.send(.submit(.link(url), id: secondID))
        try await waitUntil {
            imports.jobs.first?.duplicateItemID == "article:existing"
        }
        XCTAssertEqual(imports.jobs.map(\.id), [secondID])
        XCTAssertEqual(library.snapshot.location(of: itemID), "Research · Theory")
        library.apply(.setRead(true, itemID: itemID))
        XCTAssertEqual(library.snapshot.location(of: itemID, isRead: library.progress.status(of: itemID).isRead), "Read")
        XCTAssertEqual(library.snapshot.articles.count, 1)
        XCTAssertEqual(fakePort.startJobCalls, 0)
    }

    func testRetryStartsFreshJobWhenServerFinishedWithError() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "import-degraded-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let articlePackage = ImportPackage(
            material: Material(id: "article:retried", kind: .article, title: "Retried", sourceURL: url),
            sections: [],
            blocks: [],
            body: "Full article content."
        )
        let archiveURL = root.appending(path: "retried.tar")
        try DeliveryArchive.write(articlePackage, files: [], to: archiveURL)

        let fakePort = FakeServerPort()
        fakePort.startJobReply = ServerJob(id: "srv-degraded", phase: .running, stage: "ocr", done: nil, total: nil, error: nil)
        fakePort.jobReplies = [
            .failure(ServerError.timedOut),
            .success(
                ServerJob(
                    id: "srv-degraded",
                    phase: .done,
                    stage: "assembly",
                    done: nil,
                    total: nil,
                    error: "Could not extract text from PDF",
                    errorCode: "pdf_failed"
                )
            ),
            .success(ServerJob(id: "srv-replacement", phase: .done, stage: nil, done: nil, total: nil, error: nil))
        ]
        fakePort.deliveryURLToReturn = archiveURL

        let storage = FakeConnectionStorage()
        storage.stored = try ServerConnection(address: "https://server.example.com", token: "tok")
        let server = ServerLink(port: fakePort, storage: storage)
        let library = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await library.load()

        let imports = ImportJobs(library: library, server: server)
        let jobID = UUID()
        imports.send(.submit(.link(url), id: jobID))

        try await waitUntil {
            if case .failed = imports.jobs.first(where: { $0.id == jobID })?.phase {
                return true
            }
            return false
        }

        fakePort.startJobReply = ServerJob(id: "srv-replacement", phase: .running, stage: nil, done: nil, total: nil, error: nil)
        imports.send(.retry(jobID))
        try await waitUntil {
            imports.jobs.isEmpty
        }

        XCTAssertEqual(fakePort.startJobCalls, 2)
        XCTAssertEqual(Set(fakePort.forgottenIDs), ["srv-degraded", "srv-replacement"])
    }

    func testReattachActiveJobsLinksRunningFileJobToCardAndCompletesWithoutReupload() async throws {
        for phase in [ServerJob.Phase.running, .done] {
            try await reattachFileJob(phase)
        }
        try await reattachFileJob(.running, deletedDuringTransfer: true)
    }

    private func reattachFileJob(_ phase: ServerJob.Phase, deletedDuringTransfer: Bool = false) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "import-reattach-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let pdfURL = root.appending(path: "DeepLearning.pdf")
        try Data("%PDF-sample".utf8).write(to: pdfURL)

        let fakePort = FakeServerPort()
        let storage = FakeConnectionStorage()
        storage.stored = try ServerConnection(address: "https://server.example.com", token: "tok")
        let server = ServerLink(port: fakePort, storage: storage)
        let library = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await library.load()
        let storedID = try await library.storePlaceholder(for: .file(pdfURL))
        let digest = String(storedID.dropFirst("file:".count))
        let other = LibraryModel(
            storageURL: root.appending(path: "other"),
            cacheURL: root.appending(path: "other-cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await other.load()
        XCTAssertEqual(other.queries.item(storedID)?.kind, .link)

        let fullBook = ImportPackage(
            material: Material(id: storedID, kind: .article, title: "Deep Learning", sourceURL: nil),
            sections: [],
            blocks: [],
            body: "# Deep Learning\n\nComplete transcribed book."
        )
        let archiveURL = root.appending(path: "book.tar")
        try DeliveryArchive.write(fullBook, files: [], to: archiveURL)
        fakePort.deliveryURLToReturn = archiveURL
        fakePort.activeJobReplies = [
            ServerJob(
                id: "srv-book",
                phase: phase,
                stage: "ocr",
                done: 10,
                total: 800,
                error: nil,
                kind: "file",
                url: "DeepLearning.pdf",
                digest: digest
            )
        ]
        fakePort.jobReplies = [
            .success(
                ServerJob(
                    id: "srv-book",
                    phase: .done,
                    stage: nil,
                    done: 800,
                    total: 800,
                    error: nil,
                    kind: "file",
                    url: "DeepLearning.pdf",
                    digest: digest
                )
            )
        ]

        let imports = ImportJobs(library: library, server: server)
        fakePort.beforeDelivery = {
            fakePort.activeJobReplies = [
                ServerJob(id: "srv-book", phase: .done, stage: nil, done: nil, total: nil, error: nil)
            ]
            await imports.reattachActiveJobs()
            XCTAssertTrue(imports.jobs.first?.isPreparing == true)
            XCTAssertTrue(fakePort.forgottenIDs.isEmpty)
            fakePort.beforeDelivery = nil
            if deletedDuringTransfer {
                await library.apply(.delete(itemID: storedID))
            }
        }
        await imports.reattachActiveJobs()

        try await waitUntil {
            imports.jobs.isEmpty && !fakePort.forgottenIDs.isEmpty
        }
        if deletedDuringTransfer {
            XCTAssertNil(library.queries.item(storedID))
            await library.syncWithOtherDevices()
            XCTAssertNil(library.queries.item(storedID))
        } else {
            XCTAssertEqual(library.queries.item(storedID)?.kind, .article)
            await other.syncWithOtherDevices()
            XCTAssertEqual(other.queries.item(storedID)?.kind, .article)
            XCTAssertEqual(other.snapshot.articles.count, 1)
        }

        XCTAssertEqual(fakePort.startJobCalls, 0)
        XCTAssertEqual(fakePort.forgottenIDs, ["srv-book"])
    }

    func testReattachClearsStaleFailedJobOnceICloudDeliveredArticle() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "import-stale-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let delivered = ImportPackage(
            material: Material(id: "link:https://example.com/a", kind: .article, title: "Done", sourceURL: url),
            sections: [],
            blocks: [],
            body: "Delivered overnight via iCloud.",
            serverJobID: "srv-1"
        )
        let archiveURL = root.appending(path: "done.tar")
        try DeliveryArchive.write(delivered, files: [], to: archiveURL)

        let fakePort = FakeServerPort()
        fakePort.startJobReply = ServerJob(id: "srv-1", phase: .running, stage: "fetchingPage", done: nil, total: nil, error: nil)
        fakePort.jobReplies = [.failure(ServerError.timedOut)]

        let storage = FakeConnectionStorage()
        storage.stored = try ServerConnection(address: "https://server.example.com", token: "tok")
        let server = ServerLink(port: fakePort, storage: storage)
        let library = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await library.load()

        let imports = ImportJobs(library: library, server: server)
        let jobID = UUID()
        imports.send(.submit(.link(url), id: jobID))
        try await waitUntil {
            if case .failed = imports.jobs.first(where: { $0.id == jobID })?.phase {
                return true
            }
            return false
        }

        try await library.store(archive: archiveURL)
        await imports.reattachActiveJobs()
        XCTAssertTrue(imports.jobs.isEmpty)

        let reopened = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await reopened.load()
        fakePort.activeJobReplies = ["srv-1", "other"].map {
            ServerJob(
                id: $0,
                phase: .done,
                stage: nil,
                done: nil,
                total: nil,
                error: nil,
                kind: "import",
                url: url.absoluteString
            )
        }
        let restored = ImportJobs(library: reopened, server: server)
        await restored.reattachActiveJobs()
        XCTAssertEqual(fakePort.forgottenIDs, ["srv-1"])
        XCTAssertTrue(restored.jobs.isEmpty)

        fakePort.activeJobReplies = []
        fakePort.startJobReply = ServerJob(id: "srv-2", phase: .running, stage: nil, done: nil, total: nil, error: nil)
        fakePort.jobReplies = [.failure(ServerError.timedOut)]
        imports.send(.submit(.refresh(itemID: delivered.material.id, url: url), id: UUID()))
        try await waitUntil {
            imports.jobs.first?.issue != nil
        }
        await imports.reattachActiveJobs()
        XCTAssertNotNil(imports.job(of: delivered.material.id)?.issue)
    }

    func testServerHistoryCannotCreateACardAndDeletionCancelsItsWork() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "import-stub-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let fakePort = FakeServerPort()
        let storage = FakeConnectionStorage()
        storage.stored = try ServerConnection(address: "https://server.example.com", token: "tok")
        let server = ServerLink(port: fakePort, storage: storage)
        let library = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await library.load()

        let file = root.appending(path: "Basic Topology.pdf")
        try Data("%PDF-test".utf8).write(to: file)
        let digest = String(try ImportPackage.file(file).material.id.dropFirst("file:".count))
        fakePort.activeJobReplies = [
            ServerJob(
                id: "srv-remote-pdf",
                phase: .running,
                stage: "ocr",
                done: 12,
                total: 200,
                error: nil,
                kind: "file",
                url: "Basic Topology.pdf",
                digest: digest
            )
        ]

        let imports = ImportJobs(library: library, server: server)
        await imports.reattachActiveJobs()

        let expectedID = "file:\(digest)"
        XCTAssertNil(library.queries.item(expectedID))
        XCTAssertTrue(imports.jobs.isEmpty)
        XCTAssertTrue(fakePort.forgottenIDs.isEmpty)

        _ = try await library.storePlaceholder(for: .file(file))
        await imports.reattachActiveJobs()
        XCTAssertEqual(imports.jobs.first?.itemID, expectedID)
        imports.send(.deleted(itemID: expectedID))
        await library.apply(.delete(itemID: expectedID))
        try await waitUntil {
            fakePort.forgottenIDs.contains("srv-remote-pdf")
        }
        await imports.reattachActiveJobs()
        XCTAssertTrue(imports.jobs.isEmpty)
        XCTAssertNil(library.queries.item(expectedID))
    }

    func testReattachSyncsFailedServerJobsAndPrunesForgottenJobs() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "import-sync-fsm-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let fakePort = FakeServerPort()
        let storage = FakeConnectionStorage()
        storage.stored = try ServerConnection(address: "https://server.example.com", token: "tok")
        let server = ServerLink(port: fakePort, storage: storage)
        let library = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await library.load()

        let file = root.appending(path: "Broken.pdf")
        try Data("%PDF-incomplete".utf8).write(to: file)
        let failedDigest = String(try await library.storePlaceholder(for: .file(file)).dropFirst("file:".count))
        fakePort.activeJobReplies = [
            ServerJob(
                id: "srv-failed-pdf",
                phase: .done,
                stage: "export",
                done: nil,
                total: nil,
                error: "Could not extract text from PDF",
                errorCode: "pdf_failed",
                kind: "file",
                url: "Broken.pdf",
                digest: failedDigest
            ),
            ServerJob(
                id: "srv-done-clean",
                phase: .done,
                stage: nil,
                done: nil,
                total: nil,
                error: nil,
                kind: "file",
                url: "Finished.pdf",
                digest: "1111111111111111111111111111111111111111111111111111111111111111"
            )
        ]

        let imports = ImportJobs(library: library, server: server)
        let lifecycle = AppLifecycleCoordinator(library: library, imports: imports)
        await lifecycle.sync().value

        XCTAssertEqual(imports.jobs.count, 1)
        XCTAssertEqual(imports.jobs.first?.serverJobID, "srv-failed-pdf")
        XCTAssertEqual(imports.jobs.first?.itemID, "file:\(failedDigest)")
        XCTAssertEqual(imports.jobs.first?.issue?.code, "pdf_failed")

        fakePort.activeJobReplies = []
        await lifecycle.sync().value
        XCTAssertTrue(imports.jobs.isEmpty)
    }

    func testStoppedJobStaysVisibleAcrossReattach() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "import-stop-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let fakePort = FakeServerPort()
        let storage = FakeConnectionStorage()
        storage.stored = try ServerConnection(address: "https://server.example.com", token: "tok")
        let server = ServerLink(port: fakePort, storage: storage)
        let library = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await library.load()

        let file = root.appending(path: "Paused.pdf")
        try Data("%PDF-paused".utf8).write(to: file)
        let pausedDigest = String(try await library.storePlaceholder(for: .file(file)).dropFirst("file:".count))
        let remote = ServerJob(
            id: "srv-paused-pdf",
            phase: .running,
            stage: "ocr",
            done: 1,
            total: 10,
            error: nil,
            kind: "file",
            url: "Paused.pdf",
            digest: pausedDigest
        )
        fakePort.activeJobReplies = [remote]

        let imports = ImportJobs(library: library, server: server)
        await imports.reattachActiveJobs()
        let attachedID = try XCTUnwrap(imports.jobs.first?.id)
        imports.send(.stopWaiting(attachedID))
        XCTAssertEqual(imports.jobs.first?.isStopped, true)

        await imports.reattachActiveJobs()
        XCTAssertEqual(imports.jobs.count, 1)
        XCTAssertEqual(imports.jobs.first?.isStopped, true)

        fakePort.activeJobReplies = []
        await imports.reattachActiveJobs()
        XCTAssertEqual(imports.jobs.count, 1)
        XCTAssertEqual(imports.jobs.first?.isStopped, true)
    }

    func testFormatAgainRefreshAttachesToCardAndUpdatesLibraryImmediately() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "refresh-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let targetURL = try XCTUnwrap(URL(string: "https://x.com/example/status/123"))
        let deliveredArchive = root.appending(path: "article.tar")
        let formattedPackage = ImportPackage(
            material: Material(
                id: "article:formatted-123",
                kind: .article,
                title: "Formatted Post",
                sourceURL: targetURL
            ),
            sections: [],
            blocks: [],
            body: "Full post text from the server."
        )
        try DeliveryArchive.write(formattedPackage, files: [], to: deliveredArchive)

        let fakePort = FakeServerPort()
        fakePort.startJobReply = ServerJob(id: "srv-refresh", phase: .done, stage: nil, done: nil, total: nil, error: nil)
        fakePort.deliveryURLToReturn = deliveredArchive
        let storage = FakeConnectionStorage()
        storage.stored = try ServerConnection(address: "https://server.example.com", token: "tok")

        let library = LibraryModel(
            storageURL: root.appending(path: "app"),
            cacheURL: root.appending(path: "cache"),
            storagePort: DevFolderStorage(platform: .mac, overrideRoot: cloud)
        )
        await library.load()
        let linkID = try await library.storePlaceholder(for: .web(targetURL))
        let initialRevision = library.snapshotRevision
        XCTAssertEqual(library.queries.item(linkID)?.kind, .link)

        let imports = ImportJobs(library: library, server: ServerLink(port: fakePort, storage: storage))
        let jobID = UUID()
        imports.send(.submit(.refresh(itemID: linkID, url: targetURL), id: jobID))
        XCTAssertEqual(InProgressFilter.visibleJobs(from: imports.jobs).map(\.id), [jobID])
        XCTAssertEqual(imports.job(of: linkID)?.id, jobID)

        try await waitUntil {
            imports.jobs.isEmpty
        }

        XCTAssertGreaterThan(library.snapshotRevision, initialRevision)
        XCTAssertNil(library.queries.item(linkID))
        XCTAssertEqual(library.queries.item("article:formatted-123")?.kind, .article)
        XCTAssertEqual(library.queries.item("article:formatted-123")?.title, "Formatted Post")
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

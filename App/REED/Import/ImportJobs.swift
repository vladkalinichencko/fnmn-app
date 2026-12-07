import REEDCore
import Foundation
import Observation
import os

struct ImportJob: Identifiable, Equatable {
    enum Input: Equatable {
        case link(URL)
        case file(URL)
        case libraryFolder(URL)
        case videoFile(itemID: String, url: URL)
        case refresh(itemID: String, url: URL)
    }

    enum Place: Equatable {
        case tile
        case card(String)
    }

    enum Phase: Equatable {
        case preparing(ImportStep, on: Place)
        case failed(String, on: Place)
    }

    let id: UUID
    let input: Input
    var phase: Phase

    var itemID: String? {
        switch phase {
        case let .preparing(_, on: .card(itemID)), let .failed(_, on: .card(itemID)):
            itemID
        case .preparing(_, on: .tile), .failed(_, on: .tile):
            nil
        }
    }

    var title: String {
        switch input {
        case let .link(sourceURL):
            sourceURL.host() ?? sourceURL.absoluteString
        case let .file(fileURL):
            fileURL.lastPathComponent
        case let .libraryFolder(folderURL):
            "The \(folderURL.lastPathComponent) folder"
        case let .videoFile(_, sourceURL), let .refresh(_, sourceURL):
            sourceURL.absoluteString
        }
    }

    var fraction: Double? {
        if case let .preparing(step, _) = phase {
            return step.fraction
        }
        return nil
    }

    var readsLibraryFolder: Bool {
        if case .libraryFolder = input {
            return true
        }
        return false
    }
}

enum ImportAction {
    case submit(ImportJob.Input, id: UUID)
    case placed(UUID, itemID: String)
    case progressed(UUID, ImportStep)
    case finished(UUID)
    case failed(UUID, String)
    case retry(UUID)
    case dismiss(UUID)
    case deleted(itemID: String)
}

func importReduce(_ jobs: [ImportJob], _ action: ImportAction) -> [ImportJob] {
    var updatedJobs = jobs

    func update(_ jobID: UUID, _ mutateJob: (inout ImportJob) -> Void) {
        guard let jobIndex = updatedJobs.firstIndex(where: { $0.id == jobID }) else {
            return
        }
        mutateJob(&updatedJobs[jobIndex])
    }

    switch action {
    case let .submit(input, jobID):
        let initialJob = ImportJob(
            id: jobID,
            input: input,
            phase: .preparing(input.firstStep, on: input.place)
        )
        updatedJobs.insert(initialJob, at: 0)
    case let .placed(jobID, itemID):
        update(jobID) { job in
            guard case let .preparing(currentStep, _) = job.phase else {
                return
            }
            job.phase = .preparing(currentStep, on: .card(itemID))
        }
    case let .progressed(jobID, nextStep):
        update(jobID) { job in
            guard case let .preparing(_, place) = job.phase else {
                return
            }
            job.phase = .preparing(nextStep, on: place)
        }
    case let .finished(jobID):
        updatedJobs.removeAll { job in
            job.id == jobID && job.isPreparing
        }
    case let .failed(jobID, errorMessage):
        update(jobID) { job in
            guard case let .preparing(_, place) = job.phase else {
                return
            }
            job.phase = .failed(errorMessage, on: place)
        }
    case let .retry(jobID):
        update(jobID) { job in
            guard case let .failed(_, place) = job.phase else {
                return
            }
            job.phase = .preparing(job.input.firstStep, on: place)
        }
    case let .dismiss(jobID):
        updatedJobs.removeAll { job in
            job.id == jobID
        }
    case let .deleted(itemID):
        updatedJobs.removeAll { job in
            job.itemID == itemID
        }
    }

    return updatedJobs
}

@MainActor @Observable
final class ImportJobs {
    private(set) var jobs: [ImportJob] = []
    private let library: LibraryModel
    private let server: ServerLink
    private var shownJobID: UUID?
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]
    private static let log = Logger(subsystem: "local.reed.reader", category: "import")

    init(library: LibraryModel, server: ServerLink) {
        self.library = library
        self.server = server
    }

    func send(_ action: ImportAction) {
        let previousJobs = jobs
        let updatedJobs = importReduce(jobs, action)
        guard updatedJobs != previousJobs else {
            return
        }
        jobs = updatedJobs

        for (runningJobID, runningTask) in running
            where !jobs.contains(where: { $0.id == runningJobID && $0.isPreparing }) {
            runningTask.cancel()
            running[runningJobID] = nil
        }

        for candidateJob in jobs
            where candidateJob.isPreparing && !(previousJobs.first { $0.id == candidateJob.id }?.isPreparing ?? false) {
            running[candidateJob.id] = Task {
                await run(candidateJob)
            }
        }

        showFirstPreparingJob(ending: action)
    }

    func job(of itemID: String) -> ImportJob? {
        jobs.first { $0.itemID == itemID }
    }

    private func run(_ job: ImportJob) async {
        do {
            switch job.input {
            case let .link(sourceURL):
                try await addLink(sourceURL, job: job)
            case let .file(fileURL):
                try await addFile(fileURL, job: job)
            case let .libraryFolder(folderURL):
                try await library.linkLibraryFolder(folderURL) { importStep in
                    self.send(.progressed(job.id, importStep))
                }
            case let .videoFile(itemID, sourceURL):
                try await downloadVideo(sourceURL, itemID: itemID, jobID: job.id)
            case let .refresh(_, sourceURL):
                try await prepareOnServer(jobID: job.id) { connection in
                    try await self.server.port.startJob(url: sourceURL, connection: connection)
                }
            }
            send(.finished(job.id))
        } catch where !Task.isCancelled {
            Self.log.error("\(job.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
            send(.failed(job.id, error.localizedDescription))
        } catch {
            return
        }
    }

    private func addLink(_ link: URL, job: ImportJob) async throws {
        guard CaptureRoute.source(for: link) != nil else {
            throw CaptureError.notAWebLink
        }

        let normalizedURL = link.withoutFragment
        if job.itemID == nil {
            try await library.storeLink(normalizedURL)
            let materialID = library.snapshot.materialID(forPage: normalizedURL)
                ?? ImportPackage.link(normalizedURL).material.id
            send(.placed(job.id, itemID: materialID))
        }

        try await prepareOnServer(jobID: job.id) { connection in
            try await self.server.port.startJob(url: normalizedURL, connection: connection)
        }
    }

    private func addFile(_ url: URL, job: ImportJob) async throws {
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope {
                url.stopAccessingSecurityScopedResource()
            }
        }

        if job.itemID == nil {
            try await CloudFolder.download(url)
            send(.progressed(job.id, .saving))
            send(.placed(job.id, itemID: try await library.storeFile(url)))
        }

        send(.progressed(job.id, .sending))
        try await prepareOnServer(jobID: job.id) { connection in
            try await self.server.port.startFileJob(file: url, connection: connection) { importStep in
                self.send(.progressed(job.id, importStep))
            }
        }
    }

    private func prepareOnServer(jobID: UUID, start: (ServerConnection) async throws -> ServerJob) async throws {
        let connection = try server.configured()
        let startedServerJob = try await start(connection)
        let finishedServerJob = try await server.port.finished(startedServerJob, connection: connection) { importStep in
            send(.progressed(jobID, importStep))
        }

        do {
            guard finishedServerJob.phase == .done, finishedServerJob.error == nil else {
                throw ServerError.rejected(finishedServerJob.error ?? "The server could not prepare this item.")
            }
            let downloadedArchiveURL = try await server.port.delivery(of: finishedServerJob.id, connection: connection) { importStep in
                self.send(.progressed(jobID, importStep))
            }
            defer {
                try? FileManager.default.removeItem(at: downloadedArchiveURL)
            }
            send(.progressed(jobID, .saving))
            try await library.store(archive: downloadedArchiveURL)
        } catch {
            await forget(finishedServerJob.id, connection: connection)
            throw error
        }

        await forget(finishedServerJob.id, connection: connection)
    }

    private func forget(_ id: String, connection: ServerConnection) async {
        try? await server.port.forget(id, connection: connection)
    }

    private func downloadVideo(_ url: URL, itemID: String, jobID: UUID) async throws {
        let connection = try server.configured()
        let startedServerJob = try await server.port.startVideoDownload(url: url, connection: connection)
        let finishedServerJob = try await server.port.finished(startedServerJob, connection: connection) { importStep in
            send(.progressed(jobID, importStep))
        }

        do {
            guard finishedServerJob.phase == .done else {
                throw ServerError.rejected(finishedServerJob.error ?? "The server could not download this video.")
            }
            let downloadedVideoURL = try await server.port.videoFile(of: finishedServerJob.id, connection: connection) { importStep in
                self.send(.progressed(jobID, importStep))
            }
            defer {
                try? FileManager.default.removeItem(at: downloadedVideoURL)
            }
            send(.progressed(jobID, .saving))
            try await library.storeOriginal(downloadedVideoURL, of: itemID)
        } catch {
            await forget(finishedServerJob.id, connection: connection)
            throw error
        }

        await forget(finishedServerJob.id, connection: connection)
    }

    private func showFirstPreparingJob(ending action: ImportAction) {
        let activeBannerJob = jobs.last { $0.isPreparing }
        if activeBannerJob?.id != shownJobID, shownJobID != nil {
            let didSucceed = switch action {
            case .failed, .dismiss, .deleted:
                false
            default:
                true
            }
            ImportActivity.end(success: didSucceed)
            shownJobID = nil
        }

        guard let activeBannerJob,
              case let .preparing(activeStep, _) = activeBannerJob.phase else {
            return
        }

        if shownJobID == nil {
            shownJobID = activeBannerJob.id
            ImportActivity.start(title: activeBannerJob.title, step: activeStep)
        } else {
            ImportActivity.update(activeStep)
        }
    }
}

extension ImportJob {
    var isPreparing: Bool {
        if case .preparing = phase {
            return true
        }
        return false
    }
}

extension ImportJob.Input {
    var place: ImportJob.Place {
        if let itemID {
            return .card(itemID)
        }
        return .tile
    }

    var firstStep: ImportStep {
        switch self {
        case .link, .videoFile, .refresh:
            .sending
        case .file:
            .downloadingFromCloud
        case .libraryFolder:
            .readingLibraryFolder
        }
    }

    var itemID: String? {
        switch self {
        case let .videoFile(itemID, _), let .refresh(itemID, _):
            itemID
        default:
            nil
        }
    }
}

extension ImportStep {
    static let sending = ImportStep(text: "Sending to the server", fraction: nil, symbol: "arrow.up.circle")
    static let saving = ImportStep(text: "Saving", fraction: nil, symbol: "tray.and.arrow.down")
    static let downloadingFromCloud = ImportStep(text: "Downloading from iCloud", fraction: nil, symbol: "icloud.and.arrow.down")
    static let readingLibraryFolder = ImportStep(text: "Reading the REED folder", fraction: nil, symbol: "folder")

    static func reading(_ done: Int, of count: Int) -> ImportStep {
        ImportStep(text: "\(done) of \(count) read", fraction: Double(done) / Double(max(count, 1)), symbol: "folder")
    }
}

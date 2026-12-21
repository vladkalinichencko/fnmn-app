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
        case retryCaptions(itemID: String, url: URL)
        case serverJob(ServerJob, itemID: String)
    }

    enum Place: Equatable {
        case tile
        case card(String)
    }

    enum Phase: Equatable {
        case preparing(ImportStep, on: Place, serverJobID: String? = nil)
        case failed(UserFacingIssue, on: Place, serverJobID: String? = nil)
        case stopped(on: Place, serverJobID: String? = nil)
        case duplicate(itemID: String, notice: String)

        static func failed(_ message: String, on place: Place, serverJobID: String? = nil) -> Phase {
            .failed(
                UserFacingIssue.from(code: nil, message: message, detail: message, retryAction: .importJob),
                on: place,
                serverJobID: serverJobID
            )
        }
    }

    let id: UUID
    let input: Input
    var phase: Phase

    var itemID: String? {
        switch phase {
        case let .preparing(_, on: .card(itemID), _),
             let .failed(_, on: .card(itemID), _),
             let .stopped(on: .card(itemID), _),
             let .duplicate(itemID, _):
            itemID
        case .preparing(_, on: .tile, _),
             .failed(_, on: .tile, _),
             .stopped(on: .tile, _):
            nil
        }
    }

    var serverJobID: String? {
        switch phase {
        case let .preparing(_, _, serverJobID),
             let .failed(_, _, serverJobID),
             let .stopped(_, serverJobID):
            serverJobID
        case .duplicate:
            nil
        }
    }

    var duplicateItemID: String? {
        if case let .duplicate(itemID, _) = phase {
            return itemID
        }
        return nil
    }

    var issue: UserFacingIssue? {
        if case let .failed(issue, _, _) = phase {
            return issue
        }
        return nil
    }

    var title: String {
        switch input {
        case let .link(sourceURL):
            sourceURL.host() ?? sourceURL.absoluteString
        case let .file(fileURL):
            fileURL.lastPathComponent
        case let .libraryFolder(folderURL):
            "The \(folderURL.lastPathComponent) folder"
        case let .videoFile(_, sourceURL),
             let .refresh(_, sourceURL),
             let .retryCaptions(_, sourceURL):
            sourceURL.absoluteString
        case let .serverJob(remote, _):
            remote.url ?? remote.id
        }
    }

    var fraction: Double? {
        if case let .preparing(step, _, _) = phase {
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
    case attach(ServerJob, itemID: String, id: UUID)
    case placed(UUID, itemID: String)
    case assignedServerJob(UUID, serverJobID: String)
    case progressed(UUID, ImportStep)
    case duplicated(UUID, itemID: String, notice: String)
    case finished(UUID)
    case failed(UUID, UserFacingIssue)
    case stopWaiting(UUID)
    case cancelOnServer(UUID)
    case retry(UUID)
    case dismiss(UUID)
    case deleted(itemID: String)

    static func failed(_ id: UUID, _ message: String) -> ImportAction {
        .failed(id, UserFacingIssue.from(code: nil, message: message, detail: message, retryAction: .importJob))
    }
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
            phase: .preparing(input.firstStep, on: input.place, serverJobID: nil)
        )
        updatedJobs.insert(initialJob, at: 0)
    case let .attach(serverJob, itemID, jobID):
        let place = ImportJob.Place.card(itemID)
        let attachedPhase: ImportJob.Phase
        if serverJob.phase == .failed || serverJob.error != nil {
            let summary = serverJob.error ?? "Server could not complete this import."
            let issue = UserFacingIssue.from(
                code: serverJob.errorCode,
                message: summary,
                detail: serverJob.errorDetail ?? summary,
                retryAction: serverJob.kind == "captions" ? .captions : .importJob
            )
            attachedPhase = .failed(issue, on: place, serverJobID: serverJob.id)
        } else {
            attachedPhase = .preparing(serverJob.step, on: place, serverJobID: serverJob.id)
        }
        let attachedJob = ImportJob(
            id: jobID,
            input: .serverJob(serverJob, itemID: itemID),
            phase: attachedPhase
        )
        updatedJobs.insert(attachedJob, at: 0)
    case let .placed(jobID, itemID):
        update(jobID) { job in
            guard case let .preparing(currentStep, _, serverJobID) = job.phase else {
                return
            }
            job.phase = .preparing(currentStep, on: .card(itemID), serverJobID: serverJobID)
        }
    case let .assignedServerJob(jobID, serverJobID):
        update(jobID) { job in
            switch job.phase {
            case let .preparing(currentStep, place, _):
                job.phase = .preparing(currentStep, on: place, serverJobID: serverJobID)
            case let .failed(issue, place, _):
                job.phase = .failed(issue, on: place, serverJobID: serverJobID)
            case let .stopped(place, _):
                job.phase = .stopped(on: place, serverJobID: serverJobID)
            case .duplicate:
                break
            }
        }
    case let .progressed(jobID, nextStep):
        update(jobID) { job in
            guard case let .preparing(_, place, serverJobID) = job.phase else {
                return
            }
            job.phase = .preparing(nextStep, on: place, serverJobID: serverJobID)
        }
    case let .duplicated(jobID, itemID, notice):
        update(jobID) { job in
            guard job.isPreparing else {
                return
            }
            job.phase = .duplicate(itemID: itemID, notice: notice)
        }
    case let .finished(jobID):
        updatedJobs.removeAll { job in
            job.id == jobID && job.isPreparing
        }
    case let .failed(jobID, issue):
        update(jobID) { job in
            guard case let .preparing(_, place, serverJobID) = job.phase else {
                return
            }
            job.phase = .failed(issue, on: place, serverJobID: serverJobID)
        }
    case let .stopWaiting(jobID):
        update(jobID) { job in
            guard case let .preparing(_, place, serverJobID) = job.phase else {
                return
            }
            job.phase = .stopped(on: place, serverJobID: serverJobID)
        }
    case let .cancelOnServer(jobID):
        updatedJobs.removeAll { job in
            job.id == jobID
        }
    case let .retry(jobID):
        update(jobID) { job in
            switch job.phase {
            case let .failed(_, place, serverJobID), let .stopped(place, serverJobID):
                let nextStep: ImportStep = serverJobID != nil ? .resuming : job.input.firstStep
                job.phase = .preparing(nextStep, on: place, serverJobID: serverJobID)
                if case let .serverJob(remote, itemID) = job.input,
                   remote.kind == "import" || remote.kind == "captions",
                   let address = remote.url, let url = URL(string: address),
                   CaptureRoute.source(for: url) != nil {
                    let input: ImportJob.Input = remote.kind == "captions"
                        ? .retryCaptions(itemID: itemID, url: url)
                        : .refresh(itemID: itemID, url: url)
                    job = ImportJob(id: job.id, input: input, phase: job.phase)
                }
            case .preparing, .duplicate:
                break
            }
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
    struct Warning: Identifiable, Equatable {
        let itemID: String
        let issue: UserFacingIssue

        var id: String {
            itemID + ":" + issue.id
        }
    }

    private(set) var recentWarnings: [Warning] = []
    private let library: LibraryModel
    private let server: ServerLink
    private var shownJobID: UUID?
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]
    private static let log = Logger(subsystem: "local.reed.reader", category: "import")

    init(library: LibraryModel, server: ServerLink) {
        self.library = library
        self.server = server
    }

    func dismissWarning(_ warning: Warning) {
        recentWarnings.removeAll { $0.id == warning.id }
    }

    func send(_ action: ImportAction) {
        let previousJobs = jobs
        let updatedJobs = importReduce(jobs, action)
        guard updatedJobs != previousJobs else {
            return
        }
        jobs = updatedJobs

        switch action {
        case .deleted, .cancelOnServer:
            for removed in previousJobs where !jobs.contains(where: { $0.id == removed.id }) {
                if let id = removed.serverJobID, let connection = try? server.configured() {
                    Task {
                        try? await self.server.port.forget(id, connection: connection)
                    }
                }
            }
        default:
            break
        }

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
        jobs.first { $0.itemID == itemID && $0.duplicateItemID == nil }
    }

    func cancelDeletedCards() {
        for job in jobs {
            if let itemID = job.itemID, library.snapshot.deletedAt[itemID] != nil {
                send(.deleted(itemID: itemID))
            }
        }
    }

    func reattachActiveJobs() async {
        let folder = library.cloudFolder
        cancelDeletedCards()
        for staleJob in jobs where !staleJob.isPreparing {
            if let itemID = staleJob.itemID,
               let item = library.queries.item(itemID),
               item.kind != .link {
                send(.dismiss(staleJob.id))
            }
        }

        guard let connection = try? server.configured() else {
            return
        }
        guard let remoteJobs = try? await server.port.activeJobs(connection: connection),
              folder == library.cloudFolder, !Task.isCancelled else {
            return
        }

        let remoteIDs = Set(remoteJobs.map(\.id))
        for localJob in jobs {
            if !localJob.isPreparing, case let .serverJob(remote, _) = localJob.input,
               !remoteIDs.contains(remote.id) {
                send(.dismiss(localJob.id))
            }
        }

        for remote in remoteJobs where !remote.companion && remote.kind != "narration" && remote.kind != "videoFile" {
            guard folder == library.cloudFolder, !Task.isCancelled else {
                return
            }
            guard let itemID = cardID(for: remote) else {
                continue
            }
            if library.snapshot.deletedAt[itemID] != nil {
                try? await server.port.forget(remote.id, connection: connection)
                continue
            }
            guard let item = library.queries.item(itemID),
                  !jobs.contains(where: { $0.serverJobID == remote.id }) else {
                continue
            }
            let failed = remote.phase == .failed || remote.error != nil
            if item.kind != .link && (failed || remote.phase == .done) {
                continue
            }
            if failed && job(of: itemID) != nil {
                continue
            }
            guard await library.hasCardFile(itemID),
                  library.cloudFolder == folder,
                  library.queries.item(itemID) == item,
                  !jobs.contains(where: { $0.itemID == itemID && $0.isPreparing }) else {
                continue
            }
            for stale in jobs where stale.itemID == itemID && !stale.isPreparing {
                send(.dismiss(stale.id))
            }
            send(.attach(remote, itemID: itemID, id: UUID()))
        }
    }

    private func cardID(for remote: ServerJob) -> String? {
        if remote.kind == "file", let digest = remote.digest, !digest.isEmpty {
            return "file:\(digest)"
        }
        guard let rawURL = remote.url, let url = URL(string: rawURL)?.withoutFragment else {
            return nil
        }
        return library.snapshot.materialID(forPage: url) ?? ImportPackage.link(url).material.id
    }

    private func run(_ job: ImportJob) async {
        do {
            switch job.input {
            case let .link(sourceURL):
                let wasDuplicate = try await addLink(sourceURL, job: job)
                if wasDuplicate {
                    return
                }
            case let .file(fileURL):
                try await addFile(fileURL, job: job)
            case let .libraryFolder(folderURL):
                try await library.linkLibraryFolder(folderURL) { importStep in
                    self.send(.progressed(job.id, importStep))
                }
            case let .videoFile(_, sourceURL):
                try await transfer(job) { connection in
                    try await self.server.port.startVideoDownload(url: sourceURL, connection: connection)
                }
            case let .refresh(_, sourceURL):
                try await transfer(job) { connection in
                    try await self.server.port.startJob(url: sourceURL, connection: connection)
                }
            case let .retryCaptions(_, sourceURL):
                try await transfer(job) { connection in
                    try await self.server.port.retryCaptions(for: sourceURL, connection: connection)
                }
            case let .serverJob(remote, _):
                try await transfer(job) { connection in
                    try await self.server.port.job(remote.id, connection: connection)
                }
            }
            send(.finished(job.id))
        } catch where !Task.isCancelled {
            let issue = issueFor(error: error, input: job.input)
            Self.log.error("\(job.title, privacy: .public): \(issue.detail, privacy: .public)")
            send(.failed(job.id, issue))
        } catch {
            return
        }
    }

    private func issueFor(error: any Error, input: ImportJob.Input) -> UserFacingIssue {
        let retryKind = input.retryKind
        if let serverError = error as? ServerError {
            return serverError.userFacingIssue(retryAction: retryKind)
        }
        if let connectionError = error as? ServerConnectionError {
            return UserFacingIssue.from(
                code: "not_configured",
                message: connectionError.localizedDescription,
                detail: connectionError.localizedDescription,
                retryAction: nil
            )
        }
        return UserFacingIssue.from(error: error, retryAction: retryKind)
    }

    private func addLink(_ link: URL, job: ImportJob) async throws -> Bool {
        guard CaptureRoute.source(for: link) != nil else {
            throw CaptureError.notAWebLink
        }

        let normalizedURL = link.withoutFragment
        if job.itemID == nil,
           let existingID = library.snapshot.materialID(forPage: normalizedURL),
           let existingItem = library.queries.item(existingID),
           existingItem.kind != .link {
            send(.duplicated(job.id, itemID: existingID, notice: "Already in your library."))
            return true
        }

        if job.itemID == nil {
            try await library.storeLink(normalizedURL)
            let materialID = library.snapshot.materialID(forPage: normalizedURL)
                ?? ImportPackage.link(normalizedURL).material.id
            send(.placed(job.id, itemID: materialID))
        }

        try await transfer(job) { connection in
            try await self.server.port.startJob(url: normalizedURL, connection: connection)
        }
        return false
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
        try await transfer(job) { connection in
            try await self.server.port.startFileJob(file: url, connection: connection) { importStep in
                self.send(.progressed(job.id, importStep))
            }
        }
    }

    private func transfer(
        _ job: ImportJob,
        start: (ServerConnection) async throws -> ServerJob
    ) async throws {
        try Task.checkCancellation()
        let folder = library.cloudFolder
        let connection = try server.configured()
        let current: ServerJob
        if case .serverJob = job.input {
            current = try await start(connection)
        } else if let id = job.serverJobID {
            let known: ServerJob?
            do {
                known = try await server.port.job(id, connection: connection)
            } catch ServerError.failed(let issue) where issue.code == "job_missing" {
                known = nil
            }
            if let known, known.phase != .failed, known.error == nil {
                current = known
            } else {
                current = try await start(connection)
            }
        } else {
            current = try await start(connection)
        }
        guard jobs.contains(where: { $0.id == job.id }) else {
            try? await server.port.forget(current.id, connection: connection)
            throw CancellationError()
        }
        send(.assignedServerJob(job.id, serverJobID: current.id))
        try Task.checkCancellation()

        let progress: @MainActor (ImportStep) -> Void = { step in
            self.send(.progressed(job.id, step))
        }
        let result = try await server.port.finished(current, connection: connection, onStep: progress)
        guard result.phase == .done, result.error == nil else {
            throw ServerError.failed(result.failureIssue(retryAction: job.input.retryKind))
        }

        let download: URL
        if case .videoFile = job.input {
            download = try await server.port.videoFile(of: result.id, connection: connection, onStep: progress)
        } else {
            download = try await server.port.delivery(of: result.id, connection: connection, onStep: progress)
        }
        defer {
            try? FileManager.default.removeItem(at: download)
        }

        guard folder == library.cloudFolder else {
            send(.dismiss(job.id))
            return
        }
        cancelDeletedCards()
        try Task.checkCancellation()
        progress(.saving)
        if case let .videoFile(itemID, _) = job.input {
            try await library.storeOriginal(download, of: itemID)
        } else {
            let itemID = try await library.store(archive: download)
            recentWarnings.removeAll { $0.itemID == itemID }
            for issue in result.warningIssues {
                let warning = Warning(itemID: itemID, issue: issue)
                if !recentWarnings.contains(where: { $0.id == warning.id }) {
                    recentWarnings.append(warning)
                }
            }
        }
        if let previousID = job.serverJobID, previousID != result.id {
            try? await server.port.forget(previousID, connection: connection)
        }
        try? await server.port.forget(result.id, connection: connection)
    }

    private func showFirstPreparingJob(ending action: ImportAction) {
        let activeBannerJob = jobs.last { $0.isPreparing }
        if activeBannerJob?.id != shownJobID, shownJobID != nil {
            let didSucceed = switch action {
            case .failed, .dismiss, .deleted, .stopWaiting, .cancelOnServer:
                false
            default:
                true
            }
            ImportActivity.end(success: didSucceed)
            shownJobID = nil
        }

        guard let activeBannerJob,
              case let .preparing(activeStep, _, _) = activeBannerJob.phase else {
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
    var retryKind: UserFacingIssue.RetryKind {
        switch self {
        case .retryCaptions:
            .captions
        case .videoFile:
            .videoLoad
        case .link, .file, .libraryFolder, .refresh, .serverJob:
            .importJob
        }
    }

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
        case .retryCaptions:
            .fetchingCaptions
        case .file:
            .downloadingFromCloud
        case .libraryFolder:
            .readingLibraryFolder
        case .serverJob:
            .resuming
        }
    }

    var itemID: String? {
        switch self {
        case let .videoFile(itemID, _),
             let .refresh(itemID, _),
             let .retryCaptions(itemID, _):
            itemID
        case let .serverJob(_, itemID):
            itemID
        default:
            nil
        }
    }
}

extension ImportStep {
    static let sending = ImportStep(text: "Sending to the server", fraction: nil, symbol: "arrow.up.circle")
    static let resuming = ImportStep(text: "Checking server progress", fraction: nil, symbol: "arrow.clockwise")
    static let fetchingCaptions = ImportStep(text: "Fetching captions", fraction: nil, symbol: "captions.bubble")
    static let saving = ImportStep(text: "Saving", fraction: nil, symbol: "tray.and.arrow.down")
    static let downloadingFromCloud = ImportStep(text: "Downloading from iCloud", fraction: nil, symbol: "icloud.and.arrow.down")
    static let readingLibraryFolder = ImportStep(text: "Reading the REED folder", fraction: nil, symbol: "folder")

    static func reconnecting(preserving step: ImportStep) -> ImportStep {
        ImportStep(text: "Reconnecting to server", fraction: step.fraction, symbol: "wifi.exclamationmark")
    }

    static func reading(_ done: Int, of count: Int) -> ImportStep {
        ImportStep(text: "\(done) of \(count) read", fraction: Double(done) / Double(max(count, 1)), symbol: "folder")
    }
}

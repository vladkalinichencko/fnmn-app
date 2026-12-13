import REEDCore
import Foundation

@MainActor
protocol ServerPort {
    func check(connection: ServerConnection) async throws
    func startJob(url: URL, connection: ServerConnection) async throws -> ServerJob
    func startFileJob(file: URL, connection: ServerConnection, onStep: @escaping @MainActor (ImportStep) -> Void) async throws -> ServerJob
    func job(_ id: String, connection: ServerConnection) async throws -> ServerJob
    func delivery(of id: String, connection: ServerConnection, onStep: @escaping @MainActor (ImportStep) -> Void) async throws -> URL
    func startVideoDownload(url: URL, connection: ServerConnection) async throws -> ServerJob
    func videoFile(of id: String, connection: ServerConnection, onStep: @escaping @MainActor (ImportStep) -> Void) async throws -> URL
    func forget(_ id: String, connection: ServerConnection) async throws
    func retryCaptions(for url: URL, connection: ServerConnection) async throws -> ServerJob
    func startNarration(
        itemID: String,
        title: String,
        blocks: [NarrationBlock],
        voice: String?,
        connection: ServerConnection
    ) async throws -> String
    func narrationAudio(jobID: String, connection: ServerConnection) async throws -> Data
    func narrationTimeline(jobID: String, connection: ServerConnection) async throws -> NarrationTimeline
    func narrationStatus(connection: ServerConnection) async throws -> NarrationStatus
}

extension ServerPort {
    func finished(
        _ job: ServerJob,
        connection: ServerConnection,
        maxWait: Duration = .seconds(1800),
        pollStep: Duration = .seconds(1),
        onStep: (ImportStep) -> Void
    ) async throws -> ServerJob {
        let deadline = ContinuousClock.now + maxWait
        var currentJob = job
        var backoffSteps = 1

        while currentJob.isWaiting {
            if ContinuousClock.now >= deadline {
                throw ServerError.timedOut
            }

            onStep(currentJob.step)
            let remaining = deadline - ContinuousClock.now
            let stepDuration = min(pollStep * backoffSteps, remaining)
            if stepDuration > .zero {
                try await Task.sleep(for: stepDuration)
            }
            if ContinuousClock.now >= deadline {
                throw ServerError.timedOut
            }

            let updatedJob = try await self.job(currentJob.id, connection: connection)
            backoffSteps = updatedJob.step == currentJob.step ? min(backoffSteps + 1, 5) : 1
            currentJob = updatedJob
        }

        return currentJob
    }
}

struct ServerWarning: Decodable, Equatable, Sendable {
    let code: String?
    let message: String
    let detail: String?

    enum CodingKeys: String, CodingKey {
        case code
        case message
        case detail
    }

    init(code: String? = nil, message: String, detail: String? = nil) {
        self.code = code
        self.message = message
        self.detail = detail
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let plainMessage = try? single.decode(String.self) {
            code = nil
            message = plainMessage
            detail = nil
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decodeIfPresent(String.self, forKey: .code)
        message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
    }

    var userFacingIssue: UserFacingIssue {
        let retryKind: UserFacingIssue.RetryKind? = if let code, code.lowercased().contains("caption") {
            .captions
        } else {
            nil
        }
        return UserFacingIssue.from(
            code: code,
            message: message,
            detail: detail,
            retryAction: retryKind,
            severity: .warning
        )
    }
}

struct ServerJob: Decodable, Equatable, Sendable {
    enum Phase: String, Decodable, Sendable {
        case queued
        case running
        case done
        case failed
    }

    let id: String
    let phase: Phase
    let stage: String?
    let done: Int?
    let total: Int?
    let error: String?
    let errorCode: String?
    let errorDetail: String?
    let warnings: [ServerWarning]

    enum CodingKeys: String, CodingKey {
        case id
        case jobID = "job_id"
        case phase
        case stage
        case done
        case total
        case error
        case errorCode = "error_code"
        case errorDetail = "error_detail"
        case warnings
    }

    init(
        id: String,
        phase: Phase,
        stage: String?,
        done: Int?,
        total: Int?,
        error: String?,
        errorCode: String? = nil,
        errorDetail: String? = nil,
        warnings: [ServerWarning] = []
    ) {
        self.id = id
        self.phase = phase
        self.stage = stage
        self.done = done
        self.total = total
        self.error = error
        self.errorCode = errorCode
        self.errorDetail = errorDetail
        self.warnings = warnings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let decodedID = try container.decodeIfPresent(String.self, forKey: .id) {
            id = decodedID
        } else {
            id = try container.decode(String.self, forKey: .jobID)
        }
        phase = try container.decodeIfPresent(Phase.self, forKey: .phase) ?? .queued
        stage = try container.decodeIfPresent(String.self, forKey: .stage)
        done = try container.decodeIfPresent(Int.self, forKey: .done)
        total = try container.decodeIfPresent(Int.self, forKey: .total)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        errorCode = try container.decodeIfPresent(String.self, forKey: .errorCode)
        errorDetail = try container.decodeIfPresent(String.self, forKey: .errorDetail)
        warnings = try container.decodeIfPresent([ServerWarning].self, forKey: .warnings) ?? []
    }

    var isWaiting: Bool {
        phase == .queued || phase == .running
    }

    var warningIssues: [UserFacingIssue] {
        warnings.map(\.userFacingIssue)
    }

    func failureIssue(retryAction: UserFacingIssue.RetryKind = .importJob) -> UserFacingIssue {
        UserFacingIssue.from(
            code: errorCode,
            message: error ?? "The server could not prepare this item.",
            detail: errorDetail ?? error,
            retryAction: retryAction,
            severity: .error
        )
    }

    var step: ImportStep {
        let progressFraction = total.flatMap { totalCount in
            done.map { completedCount in
                totalCount > 0 ? Double(completedCount) / Double(totalCount) : 0
            }
        }
        let (stepText, symbolName) = described
        return ImportStep(text: stepText, fraction: progressFraction, symbol: symbolName)
    }

    private var described: (text: String, symbol: String) {
        let progressSuffix = total.map { totalCount in
            " \(done ?? 0) of \(totalCount)"
        } ?? ""

        switch phase == .queued ? "queued" : stage ?? "" {
        case "queued":
            return ("Waiting for the server", "clock")
        case "fetchingPage":
            return ("Fetching the page", "globe")
        case "fetchingAssets":
            return ("Downloading files" + progressSuffix, "arrow.down.circle")
        case "waitingForOCR":
            return ("Waiting for another PDF to finish", "clock")
        case "ocr":
            return ("Reading page" + progressSuffix, "doc.text.viewfinder")
        case "assembly":
            return ("Joining OCR with the PDF text", "doc.on.doc")
        case "footnotes":
            return ("Re-reading footnotes" + progressSuffix, "doc.text.viewfinder")
        case "formulas":
            return ("Re-reading formulas" + progressSuffix, "function")
        case "export":
            return ("Checking the result", "checkmark.seal")
        case "downloadingVideo":
            let megabyteSuffix = total.map { totalMegabytes in
                " \(done ?? 0) of \(totalMegabytes) MB"
            } ?? ""
            return ("Downloading the video" + megabyteSuffix, "arrow.down.circle")
        case "captions":
            return ("Fetching captions", "captions.bubble")
        case "narration":
            return ("Generating narration" + progressSuffix, "waveform")
        case let customStage:
            return (customStage, "gearshape")
        }
    }
}

struct ImportStep: Equatable, Sendable {
    let text: String
    let fraction: Double?
    let symbol: String
}

struct ServerClient: ServerPort {
    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 900
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    var session: URLSession = ServerClient.defaultSession
    var pauses: [Duration] = [.seconds(2), .seconds(5)]

    func check(connection: ServerConnection) async throws {
        var healthRequest = authorizedRequest(path: "health", connection: connection)
        healthRequest.timeoutInterval = 10

        let healthStatus = try await repeatingDrops {
            let (responseData, response) = try await session.data(for: healthRequest)
            try accept(response, data: responseData)
            return try JSONDecoder().decode(Health.self, from: responseData)
        }

        guard healthStatus.status == "ok" else {
            throw URLError(.badServerResponse)
        }
    }

    func startJob(url: URL, connection: ServerConnection) async throws -> ServerJob {
        var jobRequest = authorizedRequest(path: "jobs", connection: connection)
        jobRequest.httpMethod = "POST"
        jobRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        jobRequest.httpBody = try JSONEncoder().encode(JobRequest(url: url, folders: []))

        return try await repeatingDrops {
            try await decoded(ServerJob.self, for: jobRequest)
        }
    }

    func startFileJob(
        file: URL,
        connection: ServerConnection,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) async throws -> ServerJob {
        var uploadRequest = authorizedRequest(path: "files", connection: connection)
        uploadRequest.url?.append(queryItems: [URLQueryItem(name: "name", value: file.lastPathComponent)])
        uploadRequest.httpMethod = "POST"
        uploadRequest.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        uploadRequest.timeoutInterval = 600

        return try await repeatingDrops {
            let (responseData, response) = try await session.upload(
                for: uploadRequest,
                fromFile: file,
                delegate: Transfer(.sending, onStep: onStep)
            )
            try accept(response, data: responseData)
            return try JSONDecoder().decode(ServerJob.self, from: responseData)
        }
    }

    func job(_ id: String, connection: ServerConnection) async throws -> ServerJob {
        let statusRequest = authorizedRequest(path: "jobs/\(id)", connection: connection)
        return try await repeatingDrops {
            try await decoded(ServerJob.self, for: statusRequest)
        }
    }

    func delivery(
        of id: String,
        connection: ServerConnection,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) async throws -> URL {
        var packageRequest = authorizedRequest(path: "jobs/\(id)/package", connection: connection)
        packageRequest.timeoutInterval = 600

        return try await repeatingDrops {
            let (downloadedFileURL, _) = try await downloadedFile(for: packageRequest, onStep: onStep)
            return downloadedFileURL
        }
    }

    func forget(_ id: String, connection: ServerConnection) async throws {
        var deleteRequest = authorizedRequest(path: "jobs/\(id)", connection: connection)
        deleteRequest.httpMethod = "DELETE"

        _ = try await repeatingDrops {
            let (responseData, response) = try await session.data(for: deleteRequest)
            try accept(response, data: responseData)
            return responseData
        }
    }

    func startVideoDownload(url: URL, connection: ServerConnection) async throws -> ServerJob {
        var videoRequest = authorizedRequest(path: "videos", connection: connection)
        videoRequest.httpMethod = "POST"
        videoRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        videoRequest.httpBody = try JSONEncoder().encode(VideoRequest(url: url))

        return try await repeatingDrops {
            try await decoded(ServerJob.self, for: videoRequest)
        }
    }

    func videoFile(
        of id: String,
        connection: ServerConnection,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) async throws -> URL {
        var videoDownloadRequest = authorizedRequest(path: "jobs/\(id)/file", connection: connection)
        videoDownloadRequest.timeoutInterval = 600

        let (downloadedFileURL, response) = try await repeatingDrops {
            try await downloadedFile(for: videoDownloadRequest, onStep: onStep)
        }

        let suggestedExtension = response.suggestedFilename.map { filename in
            URL(filePath: filename).pathExtension
        } ?? ""
        let destinationVideoURL = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString)
            .appendingPathExtension(suggestedExtension.isEmpty ? "mp4" : suggestedExtension)
        try FileManager.default.moveItem(at: downloadedFileURL, to: destinationVideoURL)
        return destinationVideoURL
    }

    func retryCaptions(for url: URL, connection: ServerConnection) async throws -> ServerJob {
        var captionsRequest = authorizedRequest(path: "jobs/captions", connection: connection)
        captionsRequest.httpMethod = "POST"
        captionsRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        captionsRequest.httpBody = try JSONEncoder().encode(VideoRequest(url: url))

        return try await repeatingDrops {
            try await decoded(ServerJob.self, for: captionsRequest)
        }
    }

    func startNarration(
        itemID: String,
        title: String,
        blocks: [NarrationBlock],
        voice: String?,
        connection: ServerConnection
    ) async throws -> String {
        var narrationRequest = authorizedRequest(path: "narration", connection: connection)
        narrationRequest.httpMethod = "POST"
        narrationRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload = NarrationRequest(itemID: itemID, title: title, blocks: blocks, voice: voice)
        narrationRequest.httpBody = try JSONEncoder().encode(payload)

        let reply = try await repeatingDrops {
            try await decoded(JobIdentifierReply.self, for: narrationRequest)
        }
        return reply.resolvedID
    }

    func narrationAudio(jobID: String, connection: ServerConnection) async throws -> Data {
        var audioRequest = authorizedRequest(path: "narration/\(jobID)/audio", connection: connection)
        audioRequest.timeoutInterval = 600

        return try await repeatingDrops {
            let (responseData, response) = try await session.data(for: audioRequest)
            try accept(response, data: responseData)
            return responseData
        }
    }

    func narrationTimeline(jobID: String, connection: ServerConnection) async throws -> NarrationTimeline {
        let timelineRequest = authorizedRequest(path: "narration/\(jobID)/timeline", connection: connection)
        return try await repeatingDrops {
            try await decoded(NarrationTimeline.self, for: timelineRequest)
        }
    }

    func narrationStatus(connection: ServerConnection) async throws -> NarrationStatus {
        var statusRequest = authorizedRequest(path: "narration/status", connection: connection)
        statusRequest.timeoutInterval = 15

        return try await repeatingDrops {
            try await decoded(NarrationStatus.self, for: statusRequest)
        }
    }

    private func downloadedFile(
        for request: URLRequest,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) async throws -> (URL, URLResponse) {
        let (tempFileURL, response) = try await session.download(
            for: request,
            delegate: Transfer(.receiving, onStep: onStep)
        )
        do {
            try accept(response, data: Data())
        } catch {
            try? FileManager.default.removeItem(at: tempFileURL)
            throw error
        }
        return (tempFileURL, response)
    }

    private func decoded<Value: Decodable>(_ type: Value.Type, for request: URLRequest) async throws -> Value {
        let (responseData, response) = try await session.data(for: request)
        try accept(response, data: responseData)
        return try JSONDecoder().decode(type, from: responseData)
    }

    private func repeatingDrops<Value>(_ request: () async throws -> Value) async throws -> Value {
        let transientErrorCodes: Set<URLError.Code> = [
            .networkConnectionLost,
            .timedOut,
            .cannotConnectToHost,
            .notConnectedToInternet,
            .dnsLookupFailed,
            .cannotFindHost
        ]

        for pauseDuration in pauses {
            do {
                return try await request()
            } catch let urlError as URLError where transientErrorCodes.contains(urlError.code) {
                try await Task.sleep(for: pauseDuration)
            } catch ServerError.unavailable {
                try await Task.sleep(for: pauseDuration)
            }
        }

        return try await request()
    }

    private func authorizedRequest(path: String, connection: ServerConnection) -> URLRequest {
        var urlRequest = URLRequest(url: connection.endpoint.appending(path: path))
        urlRequest.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        return urlRequest
    }

    private func accept(_ response: URLResponse, data: Data) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        guard 200 ..< 300 ~= httpResponse.statusCode else {
            let serverDetail = (try? JSONDecoder().decode(FailureBody.self, from: data))?.detail
            let errorMessage = serverDetail ?? "The server returned HTTP \(httpResponse.statusCode)."
            if [408, 429, 500, 502, 503, 504].contains(httpResponse.statusCode) {
                throw ServerError.unavailable(errorMessage)
            }
            throw ServerError.rejected(errorMessage)
        }
    }

    private struct Health: Decodable {
        let status: String
    }

    private struct JobRequest: Encodable {
        let url: URL
        let folders: [String]
    }

    private struct VideoRequest: Encodable {
        let url: URL
    }

    private struct JobIdentifierReply: Decodable {
        let jobID: String?
        let id: String?

        enum CodingKeys: String, CodingKey {
            case jobID = "job_id"
            case id
        }

        var resolvedID: String {
            jobID ?? id ?? ""
        }
    }

    private struct FailureBody: Decodable {
        let detail: String
    }
}

private final class Transfer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    enum Direction {
        case sending
        case receiving
    }

    private let direction: Direction
    private let onStep: @MainActor (ImportStep) -> Void
    private var observation: NSKeyValueObservation?
    private var lastReportedPercent = -1

    init(_ direction: Direction, onStep: @escaping @MainActor (ImportStep) -> Void) {
        self.direction = direction
        self.onStep = onStep
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = switch direction {
        case .sending:
            task.observe(\.countOfBytesSent) { [weak self] observedTask, _ in
                self?.moved(observedTask.countOfBytesSent, of: observedTask.countOfBytesExpectedToSend)
            }
        case .receiving:
            task.observe(\.countOfBytesReceived) { [weak self] observedTask, _ in
                self?.moved(observedTask.countOfBytesReceived, of: observedTask.countOfBytesExpectedToReceive)
            }
        }
    }

    private func moved(_ completedBytes: Int64, of totalBytes: Int64) {
        guard totalBytes > 0 else {
            return
        }

        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                let currentPercent = Int(completedBytes * 100 / totalBytes)
                guard currentPercent != lastReportedPercent else {
                    return
                }
                lastReportedPercent = currentPercent
                onStep(step(completedBytes, of: totalBytes))
            }
        }
    }

    private func step(_ completedBytes: Int64, of totalBytes: Int64) -> ImportStep {
        let formattedProgress = "\(completedBytes.formatted(.byteCount(style: .file))) of \(totalBytes.formatted(.byteCount(style: .file)))"
        let fraction = Double(completedBytes) / Double(totalBytes)
        return switch direction {
        case .sending:
            ImportStep(text: "Sending to the server \(formattedProgress)", fraction: fraction, symbol: "arrow.up.circle")
        case .receiving:
            ImportStep(text: "Downloading \(formattedProgress)", fraction: fraction, symbol: "arrow.down.circle")
        }
    }
}

enum ServerError: Error, LocalizedError, Equatable {
    case rejected(String)
    case unavailable(String)
    case timedOut
    case failed(UserFacingIssue)

    var errorDescription: String? {
        switch self {
        case let .rejected(message), let .unavailable(message):
            return message
        case .timedOut:
            return "The server took too long to finish this job."
        case let .failed(issue):
            return issue.summary
        }
    }

    var isRecoverableByPolling: Bool {
        switch self {
        case .timedOut, .unavailable:
            return true
        case .rejected, .failed:
            return false
        }
    }

    func userFacingIssue(retryAction: UserFacingIssue.RetryKind = .importJob) -> UserFacingIssue {
        switch self {
        case let .failed(issue):
            return issue
        case .timedOut:
            return UserFacingIssue.from(
                code: "timeout",
                message: errorDescription,
                detail: "ServerError.timedOut",
                retryAction: retryAction
            )
        case let .unavailable(message):
            return UserFacingIssue.from(
                code: "server_unreachable",
                message: message,
                detail: "ServerError.unavailable: \(message)",
                retryAction: retryAction
            )
        case let .rejected(message):
            return UserFacingIssue.from(
                code: nil,
                message: message,
                detail: "ServerError.rejected: \(message)",
                retryAction: retryAction
            )
        }
    }
}

import REEDCore
import XCTest
@testable import REED

private enum StubReply {
    case response(status: Int, body: String)
    case failure(URLError.Code)
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var replies: [StubReply] = []
    private static let lock = NSLock()

    static func respond(with replies: [StubReply]) {
        lock.lock()
        self.replies = replies
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        if ["package", "file", "files", "audio"].contains(request.url?.lastPathComponent ?? "") {
            XCTAssertEqual(request.timeoutInterval, 600)
        } else {
            XCTAssertLessThanOrEqual(request.timeoutInterval, 15)
        }
        Self.lock.lock()
        let reply = Self.replies.isEmpty ? nil : Self.replies.removeFirst()
        Self.lock.unlock()
        guard let reply, let client else {
            return
        }
        switch reply {
        case let .failure(code):
            client.urlProtocol(self, didFailWithError: URLError(code))
        case let .response(status, body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data(body.utf8))
            client.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
    }
}

@MainActor
final class ServerClientTests: XCTestCase {
    func testStartingAnImportRetriesADroppedConnection() async throws {
        StubURLProtocol.respond(with: [
            .failure(.networkConnectionLost),
            .response(status: 200, body: #"{"id":"one","phase":"done"}"#),
        ])
        let client = try makeClient()

        let job = try await client.startJob(url: try XCTUnwrap(URL(string: "https://example.com")), connection: connection())

        XCTAssertEqual(job.id, "one")
    }

    func testCheckingTheServerRetriesATemporaryUnavailableResponse() async throws {
        StubURLProtocol.respond(with: [
            .response(status: 503, body: #"{"detail":"unavailable"}"#),
            .response(status: 200, body: #"{"status":"ok"}"#),
        ])
        let client = try makeClient()

        try await client.check(connection: connection())
    }

    func testDownloadingADeliveryRetriesATemporaryUnavailableResponse() async throws {
        StubURLProtocol.respond(with: [
            .response(status: 503, body: #"{"detail":"unavailable"}"#),
            .response(status: 200, body: "tar-bytes"),
        ])
        let client = try makeClient()

        let file = try await client.delivery(of: "one", connection: connection()) { _ in }
        defer {
            try? FileManager.default.removeItem(at: file)
        }

        XCTAssertEqual(try Data(contentsOf: file), Data("tar-bytes".utf8))
    }

    func testDownloadingAVideoFileRetriesATemporaryUnavailableResponse() async throws {
        StubURLProtocol.respond(with: [
            .response(status: 503, body: #"{"detail":"unavailable"}"#),
            .response(status: 200, body: "mp4-bytes"),
        ])
        let client = try makeClient()

        let file = try await client.videoFile(of: "one", connection: connection()) { _ in }
        defer {
            try? FileManager.default.removeItem(at: file)
        }

        XCTAssertEqual(try Data(contentsOf: file), Data("mp4-bytes".utf8))
    }

    func testDefaultSessionConfiguresConnectivityAndCache() {
        let configuration = ServerClient.defaultSession.configuration
        XCTAssertFalse(configuration.waitsForConnectivity)
        XCTAssertNil(configuration.urlCache)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 900)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testFinishedThrowsTimedOutWhenJobStaysRunningPastMaxWait() async throws {
        StubURLProtocol.respond(with: [
            .response(status: 200, body: #"{"id":"one","phase":"running","stage":"ocr"}"#),
            .response(status: 200, body: #"{"id":"one","phase":"running","stage":"ocr"}"#),
            .response(status: 200, body: #"{"id":"one","phase":"running","stage":"ocr"}"#),
            .response(status: 200, body: #"{"id":"one","phase":"running","stage":"ocr"}"#),
        ])
        let client = try makeClient()
        let job = ServerJob(id: "one", phase: .running, stage: "ocr", done: nil, total: nil, error: nil)

        do {
            _ = try await client.finished(
                job,
                connection: connection(),
                maxWait: .milliseconds(30),
                pollStep: .milliseconds(10)
            ) { _ in
            }
            XCTFail("Expected ServerError.timedOut")
        } catch let error as ServerError {
            XCTAssertEqual(error, .timedOut)
            XCTAssertEqual(error.errorDescription, "Companion took too long to finish this job.")
        }
    }

    func testFinishedKeepsPollingPastMaxWaitWhileJobAdvancesProgress() async throws {
        StubURLProtocol.respond(with: [
            .response(status: 200, body: #"{"id":"book","phase":"running","stage":"ocr","done":1,"total":4}"#),
            .response(status: 200, body: #"{"id":"book","phase":"running","stage":"ocr","done":2,"total":4}"#),
            .response(status: 200, body: #"{"id":"book","phase":"running","stage":"ocr","done":3,"total":4}"#),
            .response(status: 200, body: #"{"id":"book","phase":"running","stage":"assembly"}"#),
            .response(status: 200, body: #"{"id":"book","phase":"done","stage":"export"}"#),
        ])
        let client = try makeClient()
        let job = ServerJob(id: "book", phase: .running, stage: "ocr", done: 0, total: 4, error: nil)
        var seenSteps: [String] = []

        let result = try await client.finished(
            job,
            connection: connection(),
            maxWait: .milliseconds(45),
            pollStep: .milliseconds(15)
        ) { step in
            seenSteps.append(step.text)
        }

        XCTAssertEqual(result.phase, .done)
        XCTAssertEqual(seenSteps, [
            "Reading page 0 of 4",
            "Reading page 1 of 4",
            "Reading page 2 of 4",
            "Reading page 3 of 4",
            "Joining OCR with the PDF text",
        ])
    }

    func testFinishedKeepsPollingPastMaxWaitWhileWaitingInQueue() async throws {
        StubURLProtocol.respond(with: [
            .response(status: 200, body: #"{"id":"book2","phase":"running","stage":"waitingForOCR"}"#),
            .response(status: 200, body: #"{"id":"book2","phase":"running","stage":"waitingForOCR"}"#),
            .response(status: 200, body: #"{"id":"book2","phase":"running","stage":"waitingForOCR"}"#),
            .response(status: 200, body: #"{"id":"book2","phase":"running","stage":"ocr","done":1,"total":1}"#),
            .response(status: 200, body: #"{"id":"book2","phase":"done"}"#),
        ])
        let client = try makeClient()
        let job = ServerJob(id: "book2", phase: .queued, stage: nil, done: nil, total: nil, error: nil)

        let result = try await client.finished(
            job,
            connection: connection(),
            maxWait: .milliseconds(40),
            pollStep: .milliseconds(15)
        ) { _ in
        }

        XCTAssertEqual(result.phase, .done)
    }

    func testFinishedRidesOutTransientNetworkDropsAndRecovers() async throws {
        StubURLProtocol.respond(with: [
            .failure(.networkConnectionLost),
            .failure(.notConnectedToInternet),
            .response(status: 503, body: #"{"detail":"restarting"}"#),
            .response(status: 503, body: #"{"detail":"restarting"}"#),
            .response(status: 200, body: #"{"id":"book3","phase":"running","stage":"ocr","done":2,"total":4}"#),
            .response(status: 200, body: #"{"id":"book3","phase":"done"}"#),
        ])
        let client = try makeClient()
        let job = ServerJob(id: "book3", phase: .running, stage: "ocr", done: 1, total: 4, error: nil)
        var seenSteps: [ImportStep] = []

        let result = try await client.finished(
            job,
            connection: connection(),
            maxWait: .milliseconds(500),
            pollStep: .milliseconds(5)
        ) { step in
            seenSteps.append(step)
        }

        XCTAssertEqual(result.phase, .done)
        let reconnectStep = seenSteps.first { $0.text == "Reconnecting to Companion" }
        XCTAssertNotNil(reconnectStep)
        XCTAssertEqual(reconnectStep?.fraction, 0.25)
    }

    func testActiveJobsDecodesDigestFromJobsEndpoint() async throws {
        let payload = """
        [
          {"id":"pdf-1","kind":"file","url":"book.pdf","digest":"abc123","phase":"running","stage":"ocr","done":10,"total":800}
        ]
        """
        StubURLProtocol.respond(with: [.response(status: 200, body: payload)])
        let client = try makeClient()

        let active = try await client.activeJobs(connection: connection())
        XCTAssertEqual(active.count, 1)
        XCTAssertEqual(active[0].id, "pdf-1")
        XCTAssertEqual(active[0].digest, "abc123")
        XCTAssertEqual(active[0].done, 10)
        XCTAssertEqual(active[0].total, 800)
    }

    func testJobReadsServerMetadataWarningsAndNarrationProgress() throws {
        let payload = """
        {
          "job_id": "job-12", "kind": "narration", "phase": "running", "stage": "narrating",
          "done": 1, "total": 3, "folders": ["Saved"], "companion": true,
          "warnings": [
            {"code": "assets_unavailable", "summary": "Two images missing", "detail": "404", "retry_action": "retry_import"},
            {"code": "source_busy", "summary": "Try later", "retry_action": "retry_captions"},
            {"code": "voice_busy", "summary": "Voice busy", "retry_action": "retry_narration"}
          ]
        }
        """
        let job = try JSONDecoder().decode(ServerJob.self, from: Data(payload.utf8))
        XCTAssertEqual(job.id, "job-12")
        XCTAssertEqual(job.kind, "narration")
        XCTAssertEqual(job.folders, ["Saved"])
        XCTAssertTrue(job.companion)
        XCTAssertEqual(job.step.text, "Generating narration 1 of 3")
        XCTAssertEqual(job.warningIssues.first?.summary, "Two images missing")
        XCTAssertEqual(job.warningIssues.first?.detail, "404")
        XCTAssertEqual(job.warningIssues.map(\.retryAction), [.importJob, .captions, .narration])
    }

    func testJobDecodesStructuredErrorCodeDetailAndWarnings() async throws {
        let payload = """
        {
          "id": "job-9",
          "phase": "failed",
          "stage": "fetchingPage",
          "error": "Forbidden",
          "error_code": "http_403",
          "error_detail": "HTTP 403 from target host",
          "warnings": [
            {"code": "captions_unavailable", "message": "No captions", "detail": "timedtext 429"},
            "Plain warning string"
          ]
        }
        """
        StubURLProtocol.respond(with: [.response(status: 200, body: payload)])
        let client = try makeClient()
        let job = try await client.job("job-9", connection: connection())

        XCTAssertEqual(job.errorCode, "http_403")
        XCTAssertEqual(job.errorDetail, "HTTP 403 from target host")
        XCTAssertEqual(job.failureIssue().code, "http_403")
        XCTAssertEqual(job.failureIssue().summary, "This page blocked automated access.")
        XCTAssertEqual(job.warningIssues.count, 2)
        XCTAssertEqual(job.warningIssues[0].retryAction, .captions)
        XCTAssertEqual(job.warningIssues[0].severity, .warning)
        XCTAssertEqual(job.warningIssues[1].summary, "Plain warning string")
    }

    func testRetryCaptionsPostsToCaptionsEndpoint() async throws {
        StubURLProtocol.respond(with: [.response(status: 200, body: #"{"job_id":"cap-7"}"#)])
        let client = try makeClient()
        let videoURL = try XCTUnwrap(URL(string: "https://youtube.com/watch?v=abc"))

        let job = try await client.retryCaptions(for: videoURL, connection: connection())
        XCTAssertEqual(job.id, "cap-7")
        XCTAssertEqual(job.phase, .queued)
    }

    func testNarrationEndpointsRoundTripContract() async throws {
        let timelineJSON = """
        {
          "item_id": "article:1",
          "model": "kokoro",
          "duration": 12.5,
          "format": "m4a",
          "segments": [
            {"piece": 0, "start": 0.0, "end": 4.2, "text": "Hello world."}
          ]
        }
        """
        let statusJSON = """
        {
          "available": true,
          "model": "kokoro",
          "backend": "mlx",
          "reason": null
        }
        """
        StubURLProtocol.respond(with: [
            .response(status: 200, body: #"{"job_id":"nar-1"}"#),
            .response(status: 200, body: "audio-bytes"),
            .response(status: 200, body: timelineJSON),
            .response(status: 200, body: statusJSON)
        ])
        let client = try makeClient()
        let conn = try connection()

        let jobID = try await client.startNarration(
            itemID: "article:1",
            title: "Essay",
            blocks: [NarrationBlock(index: 0, text: "Hello world.")],
            voice: "af_heart",
            connection: conn
        )
        XCTAssertEqual(jobID, "nar-1")

        let audio = try await client.narrationAudio(jobID: "nar-1", connection: conn)
        XCTAssertEqual(audio, Data("audio-bytes".utf8))

        let timeline = try await client.narrationTimeline(jobID: "nar-1", connection: conn)
        XCTAssertEqual(timeline.itemID, "article:1")
        XCTAssertEqual(timeline.segments.count, 1)
        XCTAssertEqual(timeline.segments[0].piece, 0)

        let status = try await client.narrationStatus(connection: conn)
        XCTAssertTrue(status.available)
        XCTAssertEqual(status.backend, "mlx")
    }

    private func makeClient() throws -> ServerClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return ServerClient(session: URLSession(configuration: configuration), pauses: [.milliseconds(1)])
    }

    private func connection() throws -> ServerConnection {
        try ServerConnection(address: "https://server.example.com", token: "secret")
    }
}

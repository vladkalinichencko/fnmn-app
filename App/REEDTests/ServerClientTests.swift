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
        XCTAssertTrue(configuration.waitsForConnectivity)
        XCTAssertNil(configuration.urlCache)
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 60)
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
            XCTAssertEqual(error.errorDescription, "The server took too long to finish this job.")
        }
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

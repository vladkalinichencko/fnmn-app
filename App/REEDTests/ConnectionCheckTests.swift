import REEDCore
import XCTest
@testable import REED

@MainActor
private final class ControlledCheckPort: ServerPort {
    private var continuations: [String: CheckedContinuation<Void, Error>] = [:]
    private(set) var checkedAddresses: [String] = []

    func check(connection: ServerConnection) async throws {
        let address = connection.endpoint.absoluteString
        checkedAddresses.append(address)
        try await withCheckedThrowingContinuation { continuation in
            continuations[address] = continuation
        }
    }

    func finish(_ address: String, result: Result<Void, Error>) {
        guard let continuation = continuations.removeValue(forKey: address) else {
            return
        }
        continuation.resume(with: result)
    }

    func hasPending(_ address: String) -> Bool {
        continuations[address] != nil
    }

    func startJob(url: URL, connection: ServerConnection) async throws -> ServerJob {
        fatalError("unused")
    }

    func startFileJob(
        file: URL,
        connection: ServerConnection,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) async throws -> ServerJob {
        fatalError("unused")
    }

    func job(_ id: String, connection: ServerConnection) async throws -> ServerJob {
        fatalError("unused")
    }

    func delivery(
        of id: String,
        connection: ServerConnection,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) async throws -> URL {
        fatalError("unused")
    }

    func startVideoDownload(url: URL, connection: ServerConnection) async throws -> ServerJob {
        fatalError("unused")
    }

    func videoFile(
        of id: String,
        connection: ServerConnection,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) async throws -> URL {
        fatalError("unused")
    }

    func forget(_ id: String, connection: ServerConnection) async throws {
        fatalError("unused")
    }

    func retryCaptions(for url: URL, connection: ServerConnection) async throws -> ServerJob {
        fatalError("unused")
    }

    func startNarration(
        itemID: String,
        title: String,
        blocks: [NarrationBlock],
        voice: String?,
        connection: ServerConnection
    ) async throws -> String {
        fatalError("unused")
    }

    func narrationAudio(jobID: String, connection: ServerConnection) async throws -> Data {
        fatalError("unused")
    }

    func narrationTimeline(jobID: String, connection: ServerConnection) async throws -> NarrationTimeline {
        fatalError("unused")
    }

    func narrationStatus(connection: ServerConnection) async throws -> NarrationStatus {
        fatalError("unused")
    }
}

private final class InMemoryConnectionStorage: ServerConnectionStorage {
    var saved: ServerConnection?
    var saveCount = 0

    func load() -> ServerConnection? {
        saved
    }

    func save(_ connection: ServerConnection) throws {
        saved = connection
        saveCount += 1
    }
}

private final class InMemoryAPIKeyStorage: APIKeyStoragePort, @unchecked Sendable {
    private var values: [AIProvider: String] = [:]

    func load(for provider: AIProvider) -> String? {
        values[provider]
    }

    func save(_ key: String, for provider: AIProvider) throws {
        values[provider] = key
    }

    func delete(for provider: AIProvider) throws {
        values[provider] = nil
    }
}

final class ConnectionCheckTests: XCTestCase {
    func testAFailedSaveKeepsTheError() {
        XCTAssertEqual(ConnectionCheck.checking.send(.saveFailed("bad address")), .failed("bad address"))
    }

    func testAFailedCheckKeepsTheError() {
        XCTAssertEqual(ConnectionCheck.checking.send(.checkFailed("no answer")), .failed("no answer"))
    }

    func testAPassedCheckIsConnected() {
        XCTAssertEqual(ConnectionCheck.checking.send(.checkPassed), .connected)
    }

    func testEditingAFieldDropsTheLastResult() {
        XCTAssertEqual(ConnectionCheck.connected.send(.edited), .editing)
        XCTAssertEqual(ConnectionCheck.failed("no answer").send(.edited), .editing)
    }

    @MainActor
    func testCancelledCheckCompletingAfterNewerCheckCannotOverwriteKeychainOrDismiss() async {
        let port = ControlledCheckPort()
        let storage = InMemoryConnectionStorage()
        let server = ServerLink(port: port, storage: storage)
        let checker = ServerConnectionChecker()
        var dismissCount = 0

        let addressA = "https://first.example.ts.net"
        let addressB = "https://second.example.ts.net"

        checker.address = addressA
        checker.token = "token-a"
        let taskA = checker.saveAndCheck(server: server) {
            dismissCount += 1
        }
        await waitUntil {
            port.hasPending(addressA)
        }
        XCTAssertEqual(checker.status, .checking)

        checker.cancel()
        XCTAssertEqual(checker.status, .editing)

        checker.address = addressB
        checker.token = "token-b"
        let taskB = checker.saveAndCheck(server: server) {
            dismissCount += 1
        }
        await waitUntil {
            port.hasPending(addressB)
        }

        port.finish(addressB, result: .success(()))
        await taskB?.value
        XCTAssertEqual(checker.status, .connected)
        XCTAssertEqual(storage.saved?.endpoint.absoluteString, addressB)
        XCTAssertEqual(storage.saved?.token, "token-b")
        XCTAssertEqual(storage.saveCount, 1)
        XCTAssertEqual(dismissCount, 1)

        port.finish(addressA, result: .success(()))
        await taskA?.value
        XCTAssertEqual(checker.status, .connected)
        XCTAssertEqual(storage.saved?.endpoint.absoluteString, addressB)
        XCTAssertEqual(storage.saved?.token, "token-b")
        XCTAssertEqual(storage.saveCount, 1)
        XCTAssertEqual(dismissCount, 1)
    }

    @MainActor
    func testCancelledCheckFailingLateDoesNotClobberActiveCheck() async {
        let port = ControlledCheckPort()
        let storage = InMemoryConnectionStorage()
        let server = ServerLink(port: port, storage: storage)
        let checker = ServerConnectionChecker()
        var dismissCount = 0

        let addressA = "https://first.example.ts.net"
        let addressB = "https://second.example.ts.net"

        checker.address = addressA
        checker.token = "token-a"
        let taskA = checker.saveAndCheck(server: server) {
            dismissCount += 1
        }
        await waitUntil {
            port.hasPending(addressA)
        }

        checker.cancel()

        checker.address = addressB
        checker.token = "token-b"
        let taskB = checker.saveAndCheck(server: server) {
            dismissCount += 1
        }
        await waitUntil {
            port.hasPending(addressB)
        }

        port.finish(addressA, result: .failure(URLError(.timedOut)))
        await taskA?.value
        XCTAssertEqual(checker.status, .checking)
        XCTAssertEqual(dismissCount, 0)

        port.finish(addressB, result: .success(()))
        await taskB?.value
        XCTAssertEqual(checker.status, .connected)
        XCTAssertEqual(storage.saved?.endpoint.absoluteString, addressB)
        XCTAssertEqual(dismissCount, 1)
    }

    @MainActor
    func testAPIKeyStoreRoundTripsAndClearsEveryProvider() throws {
        let storage = InMemoryAPIKeyStorage()
        let store = APIKeyStore(storage: storage)

        for provider in AIProvider.allCases {
            try store.save("  sk-\(provider.rawValue)-123  ", for: provider)
            XCTAssertTrue(store.savedProviders.contains(provider))
            XCTAssertEqual(store.key(for: provider), "sk-\(provider.rawValue)-123")
        }

        try store.save("   ", for: .claude)
        XCTAssertFalse(store.savedProviders.contains(.claude))
        XCTAssertNil(store.key(for: .claude))

        try store.clear(for: .chatgpt)
        XCTAssertFalse(store.savedProviders.contains(.chatgpt))
        XCTAssertNil(store.key(for: .chatgpt))
    }

    @MainActor
    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0 ..< 50 {
            if condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

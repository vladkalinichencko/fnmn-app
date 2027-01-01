import Foundation
import Observation
import REEDCore

enum ConnectionCheck: Equatable {
    case editing
    case checking
    case connected
    case failed(String)

    enum Event {
        case edited
        case saveFailed(String)
        case checkPassed
        case checkFailed(String)
    }

    func send(_ event: Event) -> ConnectionCheck {
        switch event {
        case .edited:
            return .editing
        case let .saveFailed(message):
            return .failed(message)
        case .checkPassed:
            return .connected
        case let .checkFailed(message):
            return .failed(message)
        }
    }
}

@MainActor @Observable
final class ServerConnectionChecker {
    var address = "" {
        didSet {
            cancel()
        }
    }
    var token = "" {
        didSet {
            cancel()
        }
    }
    private(set) var status = ConnectionCheck.editing
    @ObservationIgnored private var activeRequestID = 0
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    func cancel() {
        checkTask?.cancel()
        checkTask = nil
        activeRequestID += 1
        status = status.send(.edited)
    }

    @discardableResult
    func saveAndCheck(
        server: ServerLink,
        onSuccess: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        cancel()
        let candidateConnection: ServerConnection
        do {
            candidateConnection = try ServerConnection(address: address, token: token)
        } catch {
            status = status.send(.saveFailed(error.localizedDescription))
            return nil
        }

        let requestID = activeRequestID
        status = .checking

        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else {
                return
            }
            do {
                try await server.port.check(connection: candidateConnection)
                guard !Task.isCancelled, self.activeRequestID == requestID else {
                    return
                }
                try server.save(candidateConnection)
                guard !Task.isCancelled, self.activeRequestID == requestID else {
                    return
                }
                self.checkTask = nil
                self.status = self.status.send(.checkPassed)
                onSuccess()
            } catch {
                guard !Task.isCancelled, self.activeRequestID == requestID else {
                    return
                }
                self.checkTask = nil
                self.status = self.status.send(error is CancellationError ? .edited : .checkFailed(error.localizedDescription))
            }
        }
        checkTask = task
        return task
    }
}

protocol APIKeyStoragePort: Sendable {
    func load(for provider: AIProvider) -> String?
    func save(_ key: String, for provider: AIProvider) throws
    func delete(for provider: AIProvider) throws
}

enum APIKeyStoreError: LocalizedError, Equatable {
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .keychain:
            return "Couldn't update the API key in Keychain."
        }
    }
}

struct KeychainAPIKeyStore: APIKeyStoragePort {
    func load(for provider: AIProvider) -> String? {
        KeychainCredential.apiKey(provider).read()
    }

    func save(_ key: String, for provider: AIProvider) throws {
        do {
            try KeychainCredential.apiKey(provider).save(key)
        } catch let KeychainCredentialError.status(status) {
            throw APIKeyStoreError.keychain(status)
        }
    }

    func delete(for provider: AIProvider) throws {
        do {
            try KeychainCredential.apiKey(provider).delete()
        } catch let KeychainCredentialError.status(status) {
            throw APIKeyStoreError.keychain(status)
        }
    }
}

@MainActor @Observable
final class APIKeyStore {
    private(set) var savedProviders: Set<AIProvider> = []
    private let storage: any APIKeyStoragePort

    init(storage: any APIKeyStoragePort = KeychainAPIKeyStore()) {
        self.storage = storage
    }

    func refresh() {
        var present: Set<AIProvider> = []
        for provider in AIProvider.allCases {
            if let existing = storage.load(for: provider), !existing.isEmpty {
                present.insert(provider)
            }
        }
        savedProviders = present
    }

    func key(for provider: AIProvider) -> String? {
        storage.load(for: provider)
    }

    func save(_ key: String, for provider: AIProvider) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try clear(for: provider)
            return
        }
        try storage.save(trimmed, for: provider)
        savedProviders.insert(provider)
    }

    func clear(for provider: AIProvider) throws {
        try storage.delete(for: provider)
        savedProviders.remove(provider)
    }
}

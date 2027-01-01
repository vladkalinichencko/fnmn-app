import Foundation
import REEDCore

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

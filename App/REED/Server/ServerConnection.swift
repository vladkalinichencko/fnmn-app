import Foundation
import REEDCore
import RemoteJobs

struct ServerConnection {
    let endpoint: URL
    let token: String

    init(address: String, token: String) throws {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsedEndpoint = URL(string: trimmedAddress),
              parsedEndpoint.host != nil,
              parsedEndpoint.user == nil,
              parsedEndpoint.password == nil,
              parsedEndpoint.query == nil,
              parsedEndpoint.fragment == nil,
              CaptureRoute.acceptsService(parsedEndpoint) else {
            throw ServerConnectionError.invalidAddress
        }

        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw ServerConnectionError.missingToken
        }

        self.endpoint = parsedEndpoint
        self.token = trimmedToken
    }
}

enum ServerConnectionError: LocalizedError {
    case invalidAddress
    case missingToken
    case notConfigured
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            "Enter the HTTPS address of Companion."
        case .missingToken:
            "Enter the Companion token."
        case .notConfigured:
            "Set up the Companion connection first."
        case .keychain:
            "Couldn't save the Companion token in Keychain."
        }
    }
}

protocol ServerConnectionStorage {
    func load() -> ServerConnection?
    func save(_ connection: ServerConnection) throws
}

struct KeychainServerConnectionStore: ServerConnectionStorage {
    private let addressKey = "macServiceAddress"

    func load() -> ServerConnection? {
        if let savedAddress = UserDefaults.standard.string(forKey: addressKey),
           let savedToken = KeychainCredential.serverToken.read() {
            return try? ServerConnection(address: savedAddress, token: savedToken)
        }
        return bundledConnection()
    }

    private func bundledConnection() -> ServerConnection? {
        guard let configURL = Bundle.main.url(forResource: "Connection", withExtension: "json"),
              let configData = try? Data(contentsOf: configURL),
              let configFields = try? JSONDecoder().decode([String: String].self, from: configData),
              let bundledAddress = configFields["address"],
              let bundledToken = configFields["token"] else {
            return nil
        }
        return try? ServerConnection(address: bundledAddress, token: bundledToken)
    }

    func save(_ connection: ServerConnection) throws {
        do {
            try KeychainCredential.serverToken.save(connection.token)
        } catch let KeychainCredentialError.status(status) {
            throw ServerConnectionError.keychain(status)
        }
        UserDefaults.standard.set(connection.endpoint.absoluteString, forKey: addressKey)
    }
}

typealias KeychainCredentialError = KeychainSecretError

enum KeychainCredential {
    case serverToken
    case apiKey(AIProvider)

    private var store: KeychainSecretStore {
        switch self {
        case .serverToken:
            KeychainSecretStore(
                service: Bundle.main.bundleIdentifier ?? "local.reed.reader",
                account: "macServiceToken"
            )
        case let .apiKey(provider):
            KeychainSecretStore(
                service: "local.reed.ai-keys",
                account: provider.rawValue
            )
        }
    }

    func read() -> String? {
        store.read()
    }

    func save(_ value: String) throws {
        try store.save(value)
    }

    func delete() throws {
        try store.delete()
    }
}

import REEDCore
import Foundation
import Security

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

enum KeychainCredentialError: Error, Equatable {
    case status(OSStatus)
}

enum KeychainCredential {
    case serverToken
    case apiKey(AIProvider)

    private var query: [String: Any] {
        let service: String
        let account: String
        switch self {
        case .serverToken:
            service = Bundle.main.bundleIdentifier ?? "local.reed.reader"
            account = "macServiceToken"
        case let .apiKey(provider):
            service = "local.reed.ai-keys"
            account = provider.rawValue
        }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    func read() -> String? {
        var keychainQuery = query
        keychainQuery[kSecReturnData as String] = true
        keychainQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        var keychainResult: CFTypeRef?
        guard SecItemCopyMatching(keychainQuery as CFDictionary, &keychainResult) == errSecSuccess,
              let tokenData = keychainResult as? Data else {
            return nil
        }
        return String(data: tokenData, encoding: .utf8)
    }

    func save(_ value: String) throws {
        var item = query
        let data = Data(value.utf8)
        var status = SecItemUpdate(
            item as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if status == errSecItemNotFound {
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        try check(status)
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound {
            try check(status)
        }
    }

    private func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else {
            return
        }
        throw KeychainCredentialError.status(status)
    }
}

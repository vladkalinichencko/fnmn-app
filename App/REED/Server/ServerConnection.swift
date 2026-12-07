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
            "Enter the HTTPS address of the server."
        case .missingToken:
            "Enter the server token."
        case .notConfigured:
            "Set up the server connection first."
        case .keychain:
            "Couldn't save the server token in Keychain."
        }
    }
}

protocol ServerConnectionStorage {
    func load() -> ServerConnection?
    func save(_ connection: ServerConnection) throws
}

struct KeychainServerConnectionStore: ServerConnectionStorage {
    private let addressKey = "macServiceAddress"
    private let account = "macServiceToken"

    func load() -> ServerConnection? {
        if let savedAddress = UserDefaults.standard.string(forKey: addressKey),
           let savedToken = readToken() {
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
        let keychainQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "local.reed.reader",
            kSecAttrAccount as String: account
        ]
        let tokenData = Data(connection.token.utf8)
        let updateStatus = SecItemUpdate(
            keychainQuery as CFDictionary,
            [kSecValueData as String: tokenData] as CFDictionary
        )

        if updateStatus == errSecItemNotFound {
            var newKeychainItem = keychainQuery
            newKeychainItem[kSecValueData as String] = tokenData
            newKeychainItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(newKeychainItem as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw ServerConnectionError.keychain(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw ServerConnectionError.keychain(updateStatus)
        }

        UserDefaults.standard.set(connection.endpoint.absoluteString, forKey: addressKey)
    }

    private func readToken() -> String? {
        let keychainQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "local.reed.reader",
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var keychainResult: CFTypeRef?
        guard SecItemCopyMatching(keychainQuery as CFDictionary, &keychainResult) == errSecSuccess,
              let tokenData = keychainResult as? Data else {
            return nil
        }
        return String(data: tokenData, encoding: .utf8)
    }
}

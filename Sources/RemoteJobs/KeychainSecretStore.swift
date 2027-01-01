import Foundation
import Security

public enum KeychainSecretError: Error, Equatable {
    case status(OSStatus)
}

public struct KeychainSecretStore: Sendable {
    public let service: String
    public let account: String

    public init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    public func read() -> String? {
        var keychainQuery = baseQuery
        keychainQuery[kSecReturnData as String] = true
        keychainQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        var keychainResult: CFTypeRef?
        guard SecItemCopyMatching(keychainQuery as CFDictionary, &keychainResult) == errSecSuccess,
              let tokenData = keychainResult as? Data else {
            return nil
        }
        return String(data: tokenData, encoding: .utf8)
    }

    public func save(_ value: String) throws {
        var item = baseQuery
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

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        if status != errSecItemNotFound {
            try check(status)
        }
    }

    private func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else {
            return
        }
        throw KeychainSecretError.status(status)
    }
}

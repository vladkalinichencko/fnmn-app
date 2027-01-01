import Foundation
import REEDCore

enum PreferenceStore {
    static func string(forKey key: String) -> String? {
        UserDefaults.standard.string(forKey: key)
    }

    static func dictionary(forKey key: String) -> [String: Any]? {
        UserDefaults.standard.dictionary(forKey: key)
    }

    static func set(_ value: Any?, forKey key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    static func template(for provider: AIProvider) -> String {
        provider.template { key in
            UserDefaults.standard.string(forKey: key)
        }
    }
}

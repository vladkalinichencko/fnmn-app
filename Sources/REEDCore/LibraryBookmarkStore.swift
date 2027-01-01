import Foundation

public protocol BookmarkStorage: Sendable {
    func loadBookmark() -> Data?
    func saveBookmark(_ data: Data)
    func clearBookmark()
}

public struct UserDefaultsBookmarkStorage: BookmarkStorage {
    private let key: String

    public init(key: String = "cloudFolderBookmark") {
        self.key = key
    }

    public func loadBookmark() -> Data? {
        UserDefaults.standard.data(forKey: key)
    }

    public func saveBookmark(_ data: Data) {
        UserDefaults.standard.set(data, forKey: key)
    }

    public func clearBookmark() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

import Foundation
import os

public enum StoragePlatform: Equatable, Sendable {
    case mac
    case ios

    public static var current: StoragePlatform {
        #if targetEnvironment(macCatalyst) || os(macOS)
        return .mac
        #else
        return .ios
        #endif
    }
}

public struct StorageEntry: Equatable, Sendable {
    public let id: String
    public let url: URL
    public let isPlaceholder: Bool
    public let isDirectory: Bool
    public let modificationDate: Date?

    public init(
        id: String,
        url: URL,
        isPlaceholder: Bool,
        isDirectory: Bool,
        modificationDate: Date?
    ) {
        self.id = id
        self.url = url
        self.isPlaceholder = isPlaceholder
        self.isDirectory = isDirectory
        self.modificationDate = modificationDate
    }
}

public final class StorageObservation: @unchecked Sendable {
    private let cancelBlock: @Sendable () -> Void
    private let lock = OSAllocatedUnfairLock(initialState: false)

    public init(onCancel: @escaping @Sendable () -> Void) {
        cancelBlock = onCancel
    }

    public func cancel() {
        let shouldCancel = lock.withLock { alreadyCancelled -> Bool in
            if alreadyCancelled {
                return false
            }
            alreadyCancelled = true
            return true
        }
        if shouldCancel {
            cancelBlock()
        }
    }

    deinit {
        cancel()
    }
}

public protocol SecurityScopeControlling: Sendable {
    func startAccessing(_ url: URL) -> Bool
    func stopAccessing(_ url: URL)
}

public struct SystemSecurityScopeController: SecurityScopeControlling {
    public init() {
    }

    public func startAccessing(_ url: URL) -> Bool {
        url.startAccessingSecurityScopedResource()
    }

    public func stopAccessing(_ url: URL) {
        url.stopAccessingSecurityScopedResource()
    }
}

public protocol LibraryStoragePort: Sendable {
    var requiresUserFolderSelection: Bool {
        get
    }
    func resolveRootURL() -> URL?
    func adoptFolder(_ url: URL) throws -> URL
    func enumerateEntries(in subfolder: String?) async throws -> [StorageEntry]
    func requestDownload(of url: URL) async throws
    func startObservingChanges(onChange: @escaping @Sendable () -> Void) -> StorageObservation
    func stopAccessingActiveRoot()
}

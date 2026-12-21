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

public final class DevFolderStorage: LibraryStoragePort, @unchecked Sendable {
    public static let defaultMacCloudDriveRelativePath = "Library/Mobile Documents/com~apple~CloudDocs/REED"

    private let platform: StoragePlatform
    private let overrideRoot: URL?
    private let bookmarkStore: any BookmarkStorage
    private let scopeController: any SecurityScopeControlling
    private let activeScopedURL = OSAllocatedUnfairLock<URL?>(initialState: nil)

    public init(
        platform: StoragePlatform = .current,
        overrideRoot: URL? = nil,
        bookmarkStore: any BookmarkStorage = UserDefaultsBookmarkStorage(),
        scopeController: any SecurityScopeControlling = SystemSecurityScopeController()
    ) {
        self.platform = platform
        self.overrideRoot = overrideRoot
        self.bookmarkStore = bookmarkStore
        self.scopeController = scopeController
    }

    deinit {
        stopAccessingActiveRoot()
    }

    public var requiresUserFolderSelection: Bool {
        platform == .ios && overrideRoot == nil
    }

    public static func defaultMacRootURL(
        homeDirectory: URL = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
    ) -> URL {
        homeDirectory.appending(path: defaultMacCloudDriveRelativePath, directoryHint: .isDirectory)
    }

    public func resolveRootURL() -> URL? {
        if let current = activeScopedURL.withLock({ $0 }) {
            return current
        }
        if let overrideRoot {
            return overrideRoot
        }
        if platform == .mac {
            let rootURL = Self.defaultMacRootURL()
            if !FileManager.default.fileExists(atPath: rootURL.path) {
                try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            }
            return rootURL
        }
        guard let bookmarkData = bookmarkStore.loadBookmark() else {
            return nil
        }
        var isStale = false
        guard let resolvedURL = try? URL(
            resolvingBookmarkData: bookmarkData,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        replaceScopedURL(with: resolvedURL)
        if isStale, let refreshedBookmark = try? resolvedURL.bookmarkData() {
            bookmarkStore.saveBookmark(refreshedBookmark)
        }
        return resolvedURL
    }

    public func adoptFolder(_ url: URL) throws -> URL {
        let didStartScope = scopeController.startAccessing(url)
        do {
            let bookmark = try url.bookmarkData()
            bookmarkStore.saveBookmark(bookmark)
            replaceScopedURL(with: didStartScope ? url : nil, alreadyStarted: true)
            return url
        } catch {
            if didStartScope {
                scopeController.stopAccessing(url)
            }
            throw error
        }
    }

    public func enumerateEntries(in subfolder: String?) async throws -> [StorageEntry] {
        guard let rootURL = resolveRootURL() else {
            return []
        }
        let targetFolder = subfolder.map { rootURL.appending(path: $0, directoryHint: .isDirectory) } ?? rootURL
        return try StorageEntryScanner.scan(folder: targetFolder)
    }

    public func requestDownload(of url: URL) async throws {
        try await CloudFolder.requestDownload(url)
    }

    public func startObservingChanges(onChange: @escaping @Sendable () -> Void) -> StorageObservation {
        guard let rootURL = resolveRootURL() else {
            return StorageObservation(onCancel: {})
        }
        return DirectoryChangeObserver.observe(root: rootURL, onChange: onChange)
    }

    public func stopAccessingActiveRoot() {
        let previousURL = activeScopedURL.withLock { current -> URL? in
            let old = current
            current = nil
            return old
        }
        if let previousURL {
            scopeController.stopAccessing(previousURL)
        }
    }

    private func replaceScopedURL(with newURL: URL?, alreadyStarted: Bool = false) {
        if !alreadyStarted, let newURL {
            let started = scopeController.startAccessing(newURL)
            if !started {
                stopAccessingActiveRoot()
                return
            }
        }
        let previousURL = activeScopedURL.withLock { current -> URL? in
            let old = current
            current = newURL
            return old
        }
        if let previousURL {
            scopeController.stopAccessing(previousURL)
        }
    }
}

public final class UbiquityContainerStorage: LibraryStoragePort, @unchecked Sendable {
    public static let isDocumentScopePublic = true

    private let containerIdentifier: String?
    private let urlProvider: @Sendable (String?) -> URL?

    public init(
        containerIdentifier: String? = nil,
        urlProvider: @escaping @Sendable (String?) -> URL? = { identifier in
            FileManager.default.url(forUbiquityContainerIdentifier: identifier)
        }
    ) {
        self.containerIdentifier = containerIdentifier
        self.urlProvider = urlProvider
    }

    public var requiresUserFolderSelection: Bool {
        false
    }

    public func resolveRootURL() -> URL? {
        guard let containerURL = urlProvider(containerIdentifier) else {
            return nil
        }
        let documentsURL = containerURL.appending(path: "Documents", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: documentsURL.path) {
            try? FileManager.default.createDirectory(at: documentsURL, withIntermediateDirectories: true)
        }
        return documentsURL
    }

    public func adoptFolder(_ url: URL) throws -> URL {
        resolveRootURL() ?? url
    }

    public func enumerateEntries(in subfolder: String?) async throws -> [StorageEntry] {
        guard let rootURL = resolveRootURL() else {
            return []
        }
        let targetFolder = subfolder.map { rootURL.appending(path: $0, directoryHint: .isDirectory) } ?? rootURL
        return try StorageEntryScanner.scan(folder: targetFolder)
    }

    public func requestDownload(of url: URL) async throws {
        try await CloudFolder.requestDownload(url)
    }

    public func startObservingChanges(onChange: @escaping @Sendable () -> Void) -> StorageObservation {
        let directoryObservation: StorageObservation
        if let rootURL = resolveRootURL() {
            directoryObservation = DirectoryChangeObserver.observe(root: rootURL, onChange: onChange)
        } else {
            directoryObservation = StorageObservation(onCancel: {})
        }
        let metadataObservation = MetadataQueryObserver.observe(onChange: onChange)
        return StorageObservation {
            directoryObservation.cancel()
            metadataObservation.cancel()
        }
    }

    public func stopAccessingActiveRoot() {
    }
}

public enum LibraryStorageFactory {
    public static func defaultPort(
        isDebugBuild: Bool = currentIsDebugBuild,
        platform: StoragePlatform = .current,
        ubiquityURLProvider: @escaping @Sendable (String?) -> URL? = { identifier in
            FileManager.default.url(forUbiquityContainerIdentifier: identifier)
        }
    ) -> any LibraryStoragePort {
        if !isDebugBuild, ubiquityURLProvider(nil) != nil {
            return UbiquityContainerStorage(urlProvider: ubiquityURLProvider)
        }
        return DevFolderStorage(platform: platform)
    }

    public static var currentIsDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
}

public enum StorageEntryScanner {
    public static func scan(folder: URL) throws -> [StorageEntry] {
        guard FileManager.default.fileExists(atPath: folder.path) else {
            return []
        }
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .contentModificationDateKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ]
        let rawURLs = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: keys
        )
        var entriesByID: [String: StorageEntry] = [:]
        for rawURL in rawURLs {
            let isPlaceholderName = CloudFolder.isPlaceholder(rawURL)
            let decodedURL = CloudFolder.decodedURL(of: rawURL)
            let decodedName = decodedURL.lastPathComponent
            if !isPlaceholderName && decodedName.hasPrefix(".") {
                continue
            }
            let values = try? rawURL.resourceValues(forKeys: Set(keys))
            let isEvicted = values?.isUbiquitousItem == true
                && values?.ubiquitousItemDownloadingStatus == .notDownloaded
            let isPlaceholder = isPlaceholderName || isEvicted
            let entry = StorageEntry(
                id: decodedName,
                url: decodedURL,
                isPlaceholder: isPlaceholder,
                isDirectory: values?.isDirectory ?? false,
                modificationDate: values?.contentModificationDate
            )
            if let existing = entriesByID[entry.id] {
                if existing.isPlaceholder && !entry.isPlaceholder {
                    entriesByID[entry.id] = entry
                }
            } else {
                entriesByID[entry.id] = entry
            }
        }
        return entriesByID.values.sorted { left, right in
            left.id < right.id
        }
    }
}

private enum DirectoryChangeObserver {
    static func observe(root: URL, onChange: @escaping @Sendable () -> Void) -> StorageObservation {
        let queue = DispatchQueue(label: "local.reed.storage.observer", qos: .utility)
        let directories = ["deliveries", "items", "originals"].map {
            root.appending(path: $0, directoryHint: .isDirectory)
        }
        let children = OSAllocatedUnfairLock<StorageObservation?>(initialState: nil)
        let parent = watch([root], queue: queue) {
            let replacement = watch(directories, queue: queue, onChange: onChange)
            children.withLock { current in
                if current != nil {
                    current = replacement
                }
            }
            onChange()
        }
        children.withLock { $0 = watch(directories, queue: queue, onChange: onChange) }
        return StorageObservation {
            parent.cancel()
            children.withLock { $0 = nil }
        }
    }

    private static func watch(
        _ watchedPaths: [URL],
        queue: DispatchQueue,
        onChange: @escaping @Sendable () -> Void
    ) -> StorageObservation {
        var sources: [DispatchSourceFileSystemObject] = []

        for pathURL in watchedPaths {
            let descriptor = open(pathURL.path, O_EVTONLY)
            guard descriptor >= 0 else {
                continue
            }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .rename, .delete, .extend, .attrib],
                queue: queue
            )
            source.setEventHandler(handler: onChange)
            source.setCancelHandler {
                close(descriptor)
            }
            source.resume()
            sources.append(source)
        }

        let capturedSources = sources
        return StorageObservation {
            for source in capturedSources {
                source.cancel()
            }
        }
    }
}

@MainActor
private final class MetadataQueryBox {
    private var query: NSMetadataQuery?
    private var tokens: [NSObjectProtocol] = []

    func start(onChange: @escaping @Sendable () -> Void) {
        let metadataQuery = NSMetadataQuery()
        metadataQuery.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        metadataQuery.predicate = NSPredicate(value: true)
        let center = NotificationCenter.default
        let updateToken = center.addObserver(
            forName: .NSMetadataQueryDidUpdate,
            object: metadataQuery,
            queue: .main
        ) { _ in
            onChange()
        }
        let finishToken = center.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: metadataQuery,
            queue: .main
        ) { _ in
            onChange()
        }
        query = metadataQuery
        tokens = [updateToken, finishToken]
        metadataQuery.start()
    }

    func stop() {
        query?.stop()
        query = nil
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
        tokens = []
    }
}

private enum MetadataQueryObserver {
    static func observe(onChange: @escaping @Sendable () -> Void) -> StorageObservation {
        let task = Task { @MainActor in
            let box = MetadataQueryBox()
            box.start(onChange: onChange)
            await withTaskCancellationHandler {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3600))
                }
            } onCancel: {
                Task { @MainActor in
                    box.stop()
                }
            }
            box.stop()
        }
        return StorageObservation {
            task.cancel()
        }
    }
}

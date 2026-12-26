#if os(macOS) || targetEnvironment(macCatalyst)
import CoreServices
#endif
import Darwin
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
        #if DEBUG && targetEnvironment(simulator)
        if let qaFolder = ProcessInfo.processInfo.environment["REED_UI_QA_FOLDER"], !qaFolder.isEmpty {
            return DevFolderStorage(
                platform: platform,
                overrideRoot: URL(fileURLWithPath: qaFolder, isDirectory: true)
            )
        }
        #endif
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
        let folderPath = folder.path
        var folderStat = stat()
        guard lstat(folderPath, &folderStat) == 0,
              (folderStat.st_mode & S_IFMT) == S_IFDIR else {
            return []
        }
        let rawNames = try FileManager.default.contentsOfDirectory(atPath: folderPath)
        var entriesByID: [String: StorageEntry] = [:]
        var entryStat = stat()
        for rawName in rawNames {
            let rawURL = folder.appending(path: rawName)
            let isPlaceholderName = CloudFolder.isPlaceholder(rawURL)
            let decodedURL = CloudFolder.decodedURL(of: rawURL)
            let decodedName = decodedURL.lastPathComponent
            if !isPlaceholderName && decodedName.hasPrefix(".") {
                continue
            }
            let statStatus = lstat(rawURL.path, &entryStat)
            let isDataless = statStatus == 0 && (entryStat.st_flags & UInt32(SF_DATALESS)) != 0
            let isDirectory = statStatus == 0 && (entryStat.st_mode & S_IFMT) == S_IFDIR
            let modificationDate: Date? = statStatus == 0
                ? Date(
                    timeIntervalSince1970: Double(entryStat.st_mtimespec.tv_sec)
                        + Double(entryStat.st_mtimespec.tv_nsec) / 1_000_000_000
                )
                : nil
            let entry = StorageEntry(
                id: decodedName,
                url: decodedURL,
                isPlaceholder: isPlaceholderName || isDataless,
                isDirectory: isDirectory,
                modificationDate: modificationDate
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

struct StorageEventFilter: Sendable {
    private static let relevantSubdirectories: Set<String> = [
        "deliveries",
        "items",
        "originals"
    ]
    private static let rootFiles: Set<String> = [
        "collections.json"
    ]

    #if os(macOS) || targetEnvironment(macCatalyst)
    static let historyDoneFlag = UInt32(kFSEventStreamEventFlagHistoryDone)
    static let rescanFlags = UInt32(
        kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped
            | kFSEventStreamEventFlagRootChanged
    )
    static let changeFlags = UInt32(
        kFSEventStreamEventFlagItemCreated
            | kFSEventStreamEventFlagItemRemoved
            | kFSEventStreamEventFlagItemRenamed
            | kFSEventStreamEventFlagItemModified
    )
    #else
    static let historyDoneFlag: UInt32 = 0x00000010
    static let rescanFlags: UInt32 = 0x00000001 | 0x00000002 | 0x00000004 | 0x00000020
    static let changeFlags: UInt32 = 0x00000100 | 0x00000200 | 0x00000800 | 0x00001000
    #endif

    let rootPath: String
    private let rootPrefix: String

    init(root: URL) {
        let resolved = Self.canonicalPath(of: root)
        rootPath = resolved
        rootPrefix = resolved == "/" ? "/" : resolved + "/"
    }

    static func canonicalPath(of url: URL) -> String {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
        if resolved.count > 1 && resolved.hasSuffix("/") {
            return String(resolved.dropLast())
        }
        return resolved
    }

    func shouldNotify(path rawPath: String, flags: UInt32) -> Bool {
        if (flags & Self.historyDoneFlag) != 0 {
            return false
        }
        if (flags & Self.rescanFlags) != 0 {
            return true
        }
        guard (flags & Self.changeFlags) != 0 else {
            return false
        }
        let candidatePath: String
        if rawPath == rootPath || rawPath.hasPrefix(rootPrefix) {
            candidatePath = rawPath
        } else {
            candidatePath = Self.canonicalPath(of: URL(filePath: rawPath))
        }
        if candidatePath == rootPath {
            return true
        }
        guard candidatePath.hasPrefix(rootPrefix) else {
            return false
        }
        let relative = candidatePath.dropFirst(rootPrefix.count)
        let components = relative.split(separator: "/").map(String.init)
        guard let topLevel = components.first else {
            return true
        }
        let leaf = components.last ?? topLevel
        if Self.isIgnoredTemporaryName(leaf) {
            return false
        }
        if components.count == 1 {
            return Self.relevantSubdirectories.contains(topLevel)
                || Self.rootFiles.contains(topLevel)
                || topLevel.hasSuffix(".icloud")
        }
        return Self.relevantSubdirectories.contains(topLevel)
    }

    private static func isIgnoredTemporaryName(_ name: String) -> Bool {
        if name.hasSuffix(".icloud") {
            return false
        }
        if name == ".DS_Store" {
            return true
        }
        return name.hasPrefix(".")
    }
}

private enum DirectoryChangeObserver {
    #if os(macOS) || targetEnvironment(macCatalyst)
    private static let eventLatency: CFTimeInterval = 0.05

    private final class FSEventStreamBox: @unchecked Sendable {
        let filter: StorageEventFilter
        let onChange: @Sendable () -> Void

        init(filter: StorageEventFilter, onChange: @escaping @Sendable () -> Void) {
            self.filter = filter
            self.onChange = onChange
        }
    }

    private struct FSEventStreamHandle: @unchecked Sendable {
        let stream: FSEventStreamRef
    }
    #endif

    static func observe(root: URL, onChange: @escaping @Sendable () -> Void) -> StorageObservation {
        let queue = DispatchQueue(label: "local.reed.storage.observer", qos: .utility)
        #if os(macOS) || targetEnvironment(macCatalyst)
        if let observation = observeWithFSEvents(root: root, queue: queue, onChange: onChange) {
            return observation
        }
        #endif
        return observeTopLevelDirectories(root: root, queue: queue, onChange: onChange)
    }

    #if os(macOS) || targetEnvironment(macCatalyst)
    private static func observeWithFSEvents(
        root: URL,
        queue: DispatchQueue,
        onChange: @escaping @Sendable () -> Void
    ) -> StorageObservation? {
        let filter = StorageEventFilter(root: root)
        let box = FSEventStreamBox(filter: filter, onChange: onChange)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { pointer in
                guard let pointer else {
                    return nil
                }
                _ = Unmanaged<FSEventStreamBox>.fromOpaque(pointer).retain()
                return pointer
            },
            release: { pointer in
                guard let pointer else {
                    return
                }
                Unmanaged<FSEventStreamBox>.fromOpaque(pointer).release()
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
            guard let info, count > 0 else {
                return
            }
            let streamBox = Unmanaged<FSEventStreamBox>.fromOpaque(info).takeUnretainedValue()
            let pathsArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
            let eventCount = min(count, CFArrayGetCount(pathsArray))
            var shouldFire = false
            for index in 0 ..< eventCount {
                guard let rawPointer = CFArrayGetValueAtIndex(pathsArray, index) else {
                    continue
                }
                let path = Unmanaged<CFString>.fromOpaque(rawPointer).takeUnretainedValue() as String
                let flags = eventFlags[index]
                if streamBox.filter.shouldNotify(path: path, flags: flags) {
                    shouldFire = true
                    break
                }
            }
            if shouldFire {
                streamBox.onChange()
            }
        }
        let pathsToWatch = [filter.rootPath] as CFArray
        let streamFlags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagWatchRoot
        )
        guard let stream = FSEventStreamCreate(
            nil,
            callback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            eventLatency,
            streamFlags
        ) else {
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        let handleLock = OSAllocatedUnfairLock<FSEventStreamHandle?>(
            initialState: FSEventStreamHandle(stream: stream)
        )
        return StorageObservation {
            let handle = handleLock.withLock { current -> FSEventStreamHandle? in
                let existing = current
                current = nil
                return existing
            }
            guard let activeStream = handle?.stream else {
                return
            }
            FSEventStreamStop(activeStream)
            FSEventStreamInvalidate(activeStream)
            FSEventStreamRelease(activeStream)
        }
    }
    #endif

    private static func observeTopLevelDirectories(
        root: URL,
        queue: DispatchQueue,
        onChange: @escaping @Sendable () -> Void
    ) -> StorageObservation {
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
                eventMask: [.write, .rename, .delete, .extend],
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

public struct MetadataChangeSnapshot: Equatable, Sendable {
    public let url: URL
    public let contentChangeDate: Date?

    public init(url: URL, contentChangeDate: Date?) {
        self.url = url
        self.contentChangeDate = contentChangeDate
    }
}

public struct MetadataChangeTracker: Sendable {
    private var datesByURL: [URL: Date?] = [:]

    public init() {
    }

    public mutating func seed(with entries: [MetadataChangeSnapshot]) {
        datesByURL = Dictionary(
            entries.map { ($0.url, $0.contentChangeDate) },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    public mutating func shouldNotify(
        added: [MetadataChangeSnapshot],
        removed: [URL],
        changed: [MetadataChangeSnapshot]
    ) -> Bool {
        var didChange = false
        for entry in added {
            datesByURL[entry.url] = entry.contentChangeDate
            didChange = true
        }
        for removedURL in removed {
            if datesByURL.removeValue(forKey: removedURL) != nil {
                didChange = true
            }
        }
        for entry in changed {
            if let existing = datesByURL[entry.url], existing == entry.contentChangeDate {
                continue
            }
            datesByURL[entry.url] = entry.contentChangeDate
            didChange = true
        }
        return didChange
    }
}

@MainActor
private final class MetadataQueryBox {
    private var query: NSMetadataQuery?
    private var tokens: [NSObjectProtocol] = []
    private var tracker = MetadataChangeTracker()

    func start(onChange: @escaping @Sendable () -> Void) {
        let metadataQuery = NSMetadataQuery()
        metadataQuery.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        metadataQuery.predicate = NSPredicate(value: true)
        let center = NotificationCenter.default
        let updateToken = center.addObserver(
            forName: .NSMetadataQueryDidUpdate,
            object: metadataQuery,
            queue: .main
        ) { [weak self] notification in
            let added = Self.snapshots(from: notification.userInfo?[NSMetadataQueryUpdateAddedItemsKey])
            let changed = Self.snapshots(from: notification.userInfo?[NSMetadataQueryUpdateChangedItemsKey])
            let removed = Self.urls(from: notification.userInfo?[NSMetadataQueryUpdateRemovedItemsKey])
            MainActor.assumeIsolated {
                guard let self, let activeQuery = self.query else {
                    return
                }
                activeQuery.disableUpdates()
                activeQuery.enableUpdates()
                if self.tracker.shouldNotify(added: added, removed: removed, changed: changed) {
                    onChange()
                }
            }
        }
        let finishToken = center.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: metadataQuery,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let activeQuery = self.query else {
                    return
                }
                activeQuery.disableUpdates()
                let initialEntries = Self.snapshots(from: activeQuery.results)
                activeQuery.enableUpdates()
                self.tracker.seed(with: initialEntries)
            }
        }
        query = metadataQuery
        tokens = [updateToken, finishToken]
        metadataQuery.start()
    }

    private nonisolated static func snapshots(from rawItems: Any?) -> [MetadataChangeSnapshot] {
        guard let items = rawItems as? [Any] else {
            return []
        }
        return items.compactMap { rawItem in
            guard let metadataItem = rawItem as? NSMetadataItem,
                  let itemURL = metadataItem.value(forAttribute: NSMetadataItemURLKey) as? URL else {
                return nil
            }
            let contentDate = metadataItem.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date
            return MetadataChangeSnapshot(url: itemURL, contentChangeDate: contentDate)
        }
    }

    private nonisolated static func urls(from rawItems: Any?) -> [URL] {
        guard let items = rawItems as? [Any] else {
            return []
        }
        return items.compactMap { rawItem in
            guard let metadataItem = rawItem as? NSMetadataItem else {
                return nil
            }
            return metadataItem.value(forAttribute: NSMetadataItemURLKey) as? URL
        }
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

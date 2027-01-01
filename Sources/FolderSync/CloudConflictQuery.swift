import Foundation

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

public enum CloudConflictQuery {
    private enum ConflictScope: Sendable {
        case ubiquityDocuments
        case folder(URL)

        var value: Any {
            switch self {
            case .ubiquityDocuments:
                NSMetadataQueryUbiquitousDocumentsScope
            case let .folder(url):
                url
            }
        }
    }

    public static func unresolvedConflictURLs(in cloudRoot: URL) async -> Set<URL>? {
        let isUbiquitous = (try? cloudRoot.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
        guard isUbiquitous else {
            return []
        }

        let scope: ConflictScope
        if let containerURL = FileManager.default.url(forUbiquityContainerIdentifier: nil),
           cloudRoot.standardizedFileURL.path.hasPrefix(containerURL.standardizedFileURL.path) {
            scope = .ubiquityDocuments
        } else {
            scope = .folder(cloudRoot)
        }

        return await queryUnresolvedConflicts(scope: scope)
    }

    @MainActor
    private static func queryUnresolvedConflicts(scope: ConflictScope) async -> Set<URL>? {
        await ConflictQueryBox().run(scope: scope.value)
    }
}

@MainActor
private final class ConflictQueryBox {
    private let query = NSMetadataQuery()
    private var token: NSObjectProtocol?
    private var continuation: CheckedContinuation<Set<URL>?, Never>?

    func run(scope: Any) async -> Set<URL>? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            query.searchScopes = [scope]
            query.predicate = NSPredicate(
                format: "%K == TRUE",
                NSMetadataUbiquitousItemHasUnresolvedConflictsKey
            )
            token = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering,
                object: query,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else {
                        return
                    }
                    self.finish(with: self.collectConflictedURLs())
                }
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.finish(with: nil)
            }
            query.start()
        }
    }

    private func collectConflictedURLs() -> Set<URL> {
        var conflicted = Set<URL>()
        for index in 0..<query.resultCount {
            if let item = query.result(at: index) as? NSMetadataItem,
               let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL {
                conflicted.insert(url.standardizedFileURL)
            }
        }
        return conflicted
    }

    private func finish(with urls: Set<URL>?) {
        guard let continuation else {
            return
        }
        self.continuation = nil
        if let token {
            NotificationCenter.default.removeObserver(token)
            self.token = nil
        }
        query.stop()
        continuation.resume(returning: urls)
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

public enum UbiquityMetadataWatcher {
    public static func observe(
        onChange: @escaping @Sendable () -> Void
    ) -> @Sendable () -> Void {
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
        return {
            task.cancel()
        }
    }
}

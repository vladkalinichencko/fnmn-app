import Foundation
import REEDCore

enum Original: Equatable {
    case web(URL)
    case file(URL)
}

struct ItemFolderScan: Sendable {
    let changed: [URL]
    let pending: [URL]
    let missingItemIDs: Set<String>
}

@MainActor
final class LibraryImporter {
    private let file: LibraryFile
    private let storagePort: any LibraryStoragePort

    init(
        file: LibraryFile,
        storagePort: any LibraryStoragePort = LibraryStorageFactory.defaultPort()
    ) {
        self.file = file
        self.storagePort = storagePort
    }

    var requiresUserFolderSelection: Bool {
        storagePort.requiresUserFolderSelection
    }

    func releaseScopedAccess() {
        storagePort.stopAccessingActiveRoot()
    }

    func store(
        archive: URL,
        into snapshot: LibrarySnapshot
    ) async throws -> (itemID: String, snapshot: LibrarySnapshot) {
        try await file.storeArticle(archive: archive, into: snapshot)
    }

    func preparePlaceholder(for source: Original) async throws -> (package: ImportPackage, original: URL?) {
        switch source {
        case let .web(url):
            return (.link(url), nil)
        case let .file(url):
            return (try await file.package(ofFile: url), url)
        }
    }

    func storePlaceholder(
        _ package: ImportPackage,
        original: URL?,
        into snapshot: LibrarySnapshot
    ) async throws -> (itemID: String, snapshot: LibrarySnapshot) {
        if let existing = snapshot.existingID(for: package.material) {
            return (existing, snapshot)
        }
        let updated = try await file.storeMade(package, into: snapshot, original: original)
        return (package.material.id, updated)
    }

    func adopt(_ folder: URL) async throws {
        let adoptedURL = try storagePort.adoptFolder(folder)
        await file.useCloudFolder(adoptedURL)
    }

    func relinkedFolder() async -> URL? {
        guard let resolvedURL = storagePort.resolveRootURL() else {
            return nil
        }
        await file.useCloudFolder(resolvedURL)
        return resolvedURL
    }

    func observeFolderChanges(onChange: @escaping @Sendable () -> Void) -> StorageObservation {
        storagePort.startObservingChanges(onChange: onChange)
    }

    func moveIntoCloudIfNeeded(_ snapshot: LibrarySnapshot) async throws -> LibrarySnapshot? {
        guard await file.holdsMaterialsInApp(snapshot) else {
            return nil
        }
        return try await file.moveIntoCloud(snapshot)
    }

    func refreshCatalog(in folder: URL?, into snapshot: LibrarySnapshot) async throws -> LibrarySnapshot? {
        guard let folder else {
            return nil
        }
        return try await file.applyBrowserCatalogIfChanged(from: folder, into: snapshot)
    }

    func scanChangedItems(
        in folder: URL?,
        snapshot: LibrarySnapshot,
        scannedPackages: [LibraryFile.ScannedPackageEntry]? = nil
    ) async throws -> ItemFolderScan {
        guard folder != nil else {
            return ItemFolderScan(changed: [], pending: [], missingItemIDs: [])
        }
        let scan = try await file.changedItemFolders(in: snapshot, scannedPackages: scannedPackages)
        for pendingURL in scan.pending {
            try? await storagePort.requestDownload(of: pendingURL)
        }
        let missingItemIDs = await computeMissingItemIDs(
            presentFolderNames: scan.presentFolderNames,
            articles: snapshot.articles
        )
        return ItemFolderScan(
            changed: scan.changed,
            pending: scan.pending,
            missingItemIDs: missingItemIDs
        )
    }

    func prepareItemFolder(_ packageURL: URL) async throws -> PreparedDelivery {
        try await file.prepareItemFolder(packageURL)
    }

    func applyPreparedBatch(
        _ batch: [PreparedDelivery],
        into snapshot: LibrarySnapshot
    ) async throws -> LibrarySnapshot {
        var updated = snapshot
        for item in batch {
            updated = try await file.applyPreparedDelivery(item, into: updated)
        }
        return updated
    }

    func readChangedDeliveries(
        in folder: URL?,
        snapshot: LibrarySnapshot,
        onStep: @escaping @MainActor (ImportStep) -> Void = { _ in }
    ) async throws -> (prepared: [PreparedDelivery], pending: [URL]) {
        guard let folder else {
            return ([], [])
        }
        let target = LibraryDeliveries(file: file, snapshot: snapshot, onStep: onStep)
        let syncResult = await DeliverySync.run(target, in: folder, storage: storagePort)
        guard syncResult.failures.isEmpty else {
            throw DeliverySyncError.failed(syncResult.failures.joined(separator: "; "))
        }
        return (target.prepared, syncResult.pending)
    }

    func originalFiles(in folder: URL) async throws -> [String: URL] {
        let cloudFileURLs = try await CloudFolder.files(in: folder)
        let keyedFileURLs = cloudFileURLs.map { fileURL in
            (fileURL.deletingPathExtension().lastPathComponent, fileURL)
        }
        return Dictionary(keyedFileURLs, uniquingKeysWith: { first, _ in first })
    }

    private func computeMissingItemIDs(
        presentFolderNames: Set<String>,
        articles: [ArticleEntry]
    ) async -> Set<String> {
        guard !presentFolderNames.isEmpty else {
            return []
        }
        let deliveryItemIDs = articles.compactMap { entry in
            entry.delivery != nil ? entry.material.id : nil
        }
        return await Task.detached(priority: .utility) {
            Set(
                deliveryItemIDs.filter { itemID in
                    !presentFolderNames.contains(PerArticleStateStore.folderName(for: itemID))
                }
            )
        }.value
    }
}

@MainActor
final class LibraryDeliveries: DeliveryTarget {
    let subfolder = "deliveries"
    private let file: LibraryFile
    private let snapshot: LibrarySnapshot
    private let onStep: @MainActor (ImportStep) -> Void
    private(set) var prepared: [PreparedDelivery] = []

    init(
        file: LibraryFile,
        snapshot: LibrarySnapshot,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) {
        self.file = file
        self.snapshot = snapshot
        self.onStep = onStep
    }

    func changed(_ archives: [URL]) async throws -> [URL] {
        let changedBatch = try await file.changedDeliveries(archives, in: snapshot)
        return changedBatch.deliveries
    }

    func add(_ archive: URL, index: Int, total: Int) async throws {
        onStep(.reading(index, of: total))
        let item = try await file.prepareCloudDelivery(archive)
        prepared.append(item)
    }

    func finish(_ archives: [URL]) async throws {
    }
}

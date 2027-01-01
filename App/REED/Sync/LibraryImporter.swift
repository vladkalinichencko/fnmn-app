import REEDCore
import Foundation

enum Original: Equatable {
    case web(URL)
    case file(URL)
}

@MainActor
final class LibraryImporter {
    typealias Write = (
        _ saving: Bool, _ next: @escaping @MainActor (LibrarySnapshot) async throws -> LibrarySnapshot
    ) async throws -> Void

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

    func store(archive: URL, write: Write) async throws -> String {
        var itemID: String?
        try await write(false) { [file] snapshot in
            let result = try await file.storeArticle(archive: archive, into: snapshot)
            itemID = result.itemID
            return result.snapshot
        }
        guard let itemID else {
            throw CancellationError()
        }
        return itemID
    }

    @discardableResult
    func storePlaceholder(for source: Original, write: Write) async throws -> String {
        let package: ImportPackage
        let original: URL?
        switch source {
        case let .web(url):
            package = .link(url)
            original = nil
        case let .file(url):
            package = try await file.package(ofFile: url)
            original = url
        }

        var itemID = package.material.id
        try await write(false) { [file] snapshot in
            if let existing = snapshot.existingID(for: package.material) {
                itemID = existing
                return snapshot
            }
            return try await file.storeMade(package, into: snapshot, original: original)
        }
        return itemID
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

    func moveIntoCloudIfNeeded(_ snapshot: LibrarySnapshot, write: Write) async throws {
        guard await file.holdsMaterialsInApp(snapshot) else {
            return
        }
        try await write(false) { [file] currentSnapshot in
            try await file.moveIntoCloud(currentSnapshot)
        }
    }

    func refreshCatalog(in folder: URL?, write: Write) async throws -> Bool {
        guard let folder else {
            return false
        }

        var catalogChanged = false
        try await write(true) { [file] snapshot in
            guard let updatedSnapshot = try await file.applyBrowserCatalogIfChanged(from: folder, into: snapshot) else {
                return snapshot
            }
            catalogChanged = true
            return updatedSnapshot
        }
        return catalogChanged
    }

    func readChangedItemFolders(
        in folder: URL?,
        scannedPackages: [LibraryFile.ScannedPackageEntry]? = nil,
        onStep: @escaping @MainActor (ImportStep) -> Void = { _ in },
        currentSnapshot: @escaping @MainActor () -> LibrarySnapshot,
        write: @escaping Write,
        checkpointEvery: Int = 10
    ) async throws -> [URL] {
        guard folder != nil else {
            return []
        }
        let scan = try await file.changedItemFolders(in: currentSnapshot(), scannedPackages: scannedPackages)
        await requestPendingDownloads(scan.pending)
        let failureMessages = try await applyChangedPackages(
            scan.changed,
            onStep: onStep,
            checkpointEvery: checkpointEvery,
            write: write
        )
        try await pruneMissingItems(
            presentFolderNames: scan.presentFolderNames,
            currentSnapshot: currentSnapshot,
            write: write
        )
        guard failureMessages.isEmpty else {
            throw DeliverySyncError.failed(failureMessages.joined(separator: "; "))
        }
        return scan.pending
    }

    private func requestPendingDownloads(_ pendingURLs: [URL]) async {
        for pendingURL in pendingURLs {
            try? await storagePort.requestDownload(of: pendingURL)
        }
    }

    private func applyChangedPackages(
        _ packageURLs: [URL],
        onStep: @escaping @MainActor (ImportStep) -> Void,
        checkpointEvery: Int,
        write: @escaping Write
    ) async throws -> [String] {
        var batch: [PreparedDelivery] = []
        var failureMessages: [String] = []
        for (index, packageURL) in packageURLs.enumerated() {
            if Task.isCancelled {
                break
            }
            onStep(.reading(index, of: packageURLs.count))
            do {
                batch.append(try await file.prepareItemFolder(packageURL))
                if batch.count >= checkpointEvery {
                    try await commitPreparedBatch(batch, write: write)
                    batch = []
                }
            } catch {
                failureMessages.append("\(packageURL.deletingLastPathComponent().lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !batch.isEmpty {
            try await commitPreparedBatch(batch, write: write)
        }
        return failureMessages
    }

    private func commitPreparedBatch(_ batch: [PreparedDelivery], write: @escaping Write) async throws {
        try await write(true) { snapshot in
            var updated = snapshot
            for item in batch {
                updated = try await self.file.applyPreparedDelivery(item, into: updated)
            }
            return updated
        }
    }

    private func pruneMissingItems(
        presentFolderNames: Set<String>,
        currentSnapshot: @escaping @MainActor () -> LibrarySnapshot,
        write: @escaping Write
    ) async throws {
        guard !presentFolderNames.isEmpty else {
            return
        }
        let deliveryItemIDs = currentSnapshot().articles.compactMap { entry in
            entry.delivery != nil ? entry.material.id : nil
        }
        let missingItemIDs = await Task.detached(priority: .utility) {
            Set(
                deliveryItemIDs.filter { itemID in
                    !presentFolderNames.contains(PerArticleStateStore.folderName(for: itemID))
                }
            )
        }.value
        guard !missingItemIDs.isEmpty else {
            return
        }
        try await write(true) { snapshot in
            var updated = snapshot
            updated.articles.removeAll { entry in
                entry.delivery != nil && missingItemIDs.contains(entry.material.id)
            }
            return updated
        }
    }

    func readChangedDeliveries(
        in folder: URL?,
        onStep: @escaping @MainActor (ImportStep) -> Void = { _ in },
        currentSnapshot: @escaping @MainActor () -> LibrarySnapshot,
        write: @escaping Write
    ) async throws -> [URL] {
        let target = LibraryDeliveries(file: file, currentSnapshot: currentSnapshot, write: write, onStep: onStep)
        guard let folder else {
            return []
        }
        let syncResult = await DeliverySync.run(target, in: folder, storage: storagePort)
        guard syncResult.failures.isEmpty else {
            throw DeliverySyncError.failed(syncResult.failures.joined(separator: "; "))
        }
        return syncResult.pending
    }

    func originalFiles(in folder: URL) async throws -> [String: URL] {
        let cloudFileURLs = try await CloudFolder.files(in: folder)
        let keyedFileURLs = cloudFileURLs.map { fileURL in
            (fileURL.deletingPathExtension().lastPathComponent, fileURL)
        }
        return Dictionary(keyedFileURLs, uniquingKeysWith: { first, _ in first })
    }
}

@MainActor
final class LibraryDeliveries: DeliveryTarget {
    let subfolder = "deliveries"
    private let file: LibraryFile
    private let currentSnapshot: @MainActor () -> LibrarySnapshot
    private let write: LibraryImporter.Write
    private let onStep: @MainActor (ImportStep) -> Void
    private let checkpointEvery: Int
    private var pending: [PreparedDelivery] = []

    init(
        file: LibraryFile,
        currentSnapshot: @escaping @MainActor () -> LibrarySnapshot,
        write: @escaping LibraryImporter.Write,
        onStep: @escaping @MainActor (ImportStep) -> Void,
        checkpointEvery: Int = 10
    ) {
        self.file = file
        self.currentSnapshot = currentSnapshot
        self.write = write
        self.onStep = onStep
        self.checkpointEvery = checkpointEvery
    }

    func changed(_ archives: [URL]) async throws -> [URL] {
        let changedBatch = try await file.changedDeliveries(archives, in: currentSnapshot())
        return changedBatch.deliveries
    }

    func add(_ archive: URL, index: Int, total: Int) async throws {
        onStep(.reading(index, of: total))
        let prepared = try await file.prepareCloudDelivery(archive)
        pending.append(prepared)
        if pending.count >= checkpointEvery {
            try await publish()
        }
    }

    func finish(_ archives: [URL]) async throws {
        try await publish()
    }

    private func publish() async throws {
        guard !pending.isEmpty else {
            return
        }

        let queuedDeliveries = pending
        try await write(true) { snapshot in
            var updatedSnapshot = snapshot
            for preparedDelivery in queuedDeliveries {
                updatedSnapshot = try await self.file.applyPreparedDelivery(preparedDelivery, into: updatedSnapshot)
            }
            return updatedSnapshot
        }
        pending = []
    }
}

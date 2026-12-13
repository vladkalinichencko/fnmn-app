import REEDCore
import Foundation

@MainActor
final class LibraryImporter {
    typealias Write = (
        _ saving: Bool, _ next: @escaping @MainActor (LibrarySnapshot) async throws -> LibrarySnapshot
    ) async throws -> Void

    private let file: LibraryFile
    private let storagePort: any LibraryStoragePort
    private let scopeController: any SecurityScopeControlling
    private var scopedFolderURL: URL?

    init(
        file: LibraryFile,
        storagePort: any LibraryStoragePort = LibraryStorageFactory.defaultPort(),
        scopeController: any SecurityScopeControlling = SystemSecurityScopeController()
    ) {
        self.file = file
        self.storagePort = storagePort
        self.scopeController = scopeController
    }

    var requiresUserFolderSelection: Bool {
        storagePort.requiresUserFolderSelection
    }

    func releaseScopedAccess() {
        if let activeScopedURL = scopedFolderURL {
            scopeController.stopAccessing(activeScopedURL)
            scopedFolderURL = nil
        }
        storagePort.stopAccessingActiveRoot()
    }

    func store(archive: URL, write: Write) async throws {
        try await write(false) { [file] snapshot in
            try await file.storeArticle(archive: archive, into: snapshot)
        }
    }

    func storeLink(_ url: URL, write: Write) async throws {
        try await write(false) { [file] snapshot in
            try await file.storeMade(.link(url), into: snapshot)
        }
    }

    func storeFile(_ picked: URL, write: Write) async throws -> String {
        let importedPackage = try await file.package(ofFile: picked)
        try await write(false) { [file] snapshot in
            try await file.storeMade(importedPackage, into: snapshot)
        }
        return importedPackage.material.id
    }

    func adopt(_ folder: URL) async throws {
        let didStart = scopeController.startAccessing(folder)
        do {
            let adoptedURL = try storagePort.adoptFolder(folder)
            replaceScopedFolder(with: didStart ? adoptedURL : nil, alreadyStarted: true)
            await file.useCloudFolder(adoptedURL)
        } catch {
            if didStart {
                scopeController.stopAccessing(folder)
            }
            throw error
        }
    }

    func relinkedFolder() async -> URL? {
        guard let resolvedURL = storagePort.resolveRootURL() else {
            return nil
        }
        let didStart = scopeController.startAccessing(resolvedURL)
        replaceScopedFolder(with: didStart ? resolvedURL : nil, alreadyStarted: true)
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

    func readFolder(
        _ folder: URL,
        onStep: @escaping @MainActor (ImportStep) -> Void,
        write: @escaping Write
    ) async throws {
        onStep(.readingLibraryFolder)
        _ = try await refreshCatalog(in: folder, write: write)
        _ = try await readChangedDeliveries(in: folder, onStep: onStep, write: write)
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

    func readChangedDeliveries(
        in folder: URL?,
        onStep: @escaping @MainActor (ImportStep) -> Void = { _ in },
        write: @escaping Write
    ) async throws -> [URL] {
        let target = LibraryDeliveries(file: file, write: write, onStep: onStep)
        let syncResult = await DeliverySync.run(target, in: folder)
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

    private func replaceScopedFolder(with nextURL: URL?, alreadyStarted: Bool) {
        if !alreadyStarted, let nextURL {
            guard scopeController.startAccessing(nextURL) else {
                if let previous = scopedFolderURL {
                    scopeController.stopAccessing(previous)
                    scopedFolderURL = nil
                }
                return
            }
        }
        if let previous = scopedFolderURL, previous != nextURL {
            scopeController.stopAccessing(previous)
        }
        scopedFolderURL = nextURL
    }
}

@MainActor
final class LibraryDeliveries: DeliveryTarget {
    let subfolder = "deliveries"
    private let file: LibraryFile
    private let write: LibraryImporter.Write
    private let onStep: @MainActor (ImportStep) -> Void
    private let checkpointEvery: Int
    private var pending: [PreparedDelivery] = []

    init(
        file: LibraryFile,
        write: @escaping LibraryImporter.Write,
        onStep: @escaping @MainActor (ImportStep) -> Void,
        checkpointEvery: Int = 10
    ) {
        self.file = file
        self.write = write
        self.onStep = onStep
        self.checkpointEvery = checkpointEvery
    }

    func changed(_ archives: [URL]) async throws -> [URL] {
        var changedArchiveURLs: [URL] = []
        try await write(true) { [file] snapshot in
            let changedBatch = try await file.changedDeliveries(archives, in: snapshot)
            changedArchiveURLs = changedBatch.deliveries
            return changedBatch.snapshot
        }
        return changedArchiveURLs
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

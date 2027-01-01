import CryptoKit
import FolderSync
import Foundation
import MediaPipeline

extension LibraryFile {
    public func storeOriginal(_ file: URL, of entry: ArticleEntry) throws {
        guard let originalFilename = entry.originalName(pathExtension: file.pathExtension) else {
            throw LibraryError.cloudFolderMissing
        }
        let destinationURL = try requireCloudFolder().appending(path: "originals").appending(path: originalFilename)
        try CoordinatedFileIO.placeInCloud(file, at: destinationURL)
    }

    public func removeOriginal(_ file: URL) throws {
        try CoordinatedFileIO.remove(at: file)
    }

    public func removeDelivery(of entry: ArticleEntry) throws {
        if let cloudFolder {
            let itemFolderURL = PerArticleStateStore(cloudRoot: cloudFolder).itemFolder(for: entry.material.id)
            let packageURL = itemFolderURL.appending(path: PerArticleStateStore.packageFileName)
            let assetsURL = itemFolderURL.appending(path: "assets", directoryHint: .isDirectory)
            for targetURL in [packageURL, assetsURL] where FileManager.default.fileExists(atPath: targetURL.path) {
                do {
                    try removeOriginal(targetURL)
                } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                    continue
                }
            }
        }
        guard let archiveURL = deliveryURL(of: entry) else {
            return
        }
        do {
            try removeOriginal(archiveURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return
        }
    }

    public func storeMade(
        _ package: ImportPackage,
        into snapshot: LibrarySnapshot,
        original: URL? = nil
    ) throws -> LibrarySnapshot {
        let archiveURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".tar")
        defer {
            try? FileManager.default.removeItem(at: archiveURL)
        }

        try DeliveryArchive.write(package, files: [], to: archiveURL)
        return try storeArticle(archive: archiveURL, into: snapshot, original: original).snapshot
    }

    public func storeArticle(
        archive: URL,
        into snapshot: LibrarySnapshot,
        original: URL? = nil
    ) throws -> (snapshot: LibrarySnapshot, itemID: String) {
        let packageURL = try Self.publishItemFolder(
            archive,
            in: requireCloudFolder(),
            original: original.map { ($0, $0.pathExtension) }
        )
        let prepared = try prepareItemFolder(packageURL)
        let updatedSnapshot = try applyPreparedDelivery(prepared, into: snapshot)
        try save(updatedSnapshot, previous: snapshot)
        return (updatedSnapshot, prepared.package.material.id)
    }

    public static func publishItemFolder(
        _ archive: URL,
        in cloudFolder: URL,
        original: (file: URL, pathExtension: String)? = nil
    ) throws -> URL {
        let stagingFolder = FileManager.default.temporaryDirectory.appending(path: "reed-item-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: stagingFolder)
        }
        let package = try DeliveryArchive(url: archive).unpack { (_: ImportPackage, entryPath: String) in
            guard let destinationURL = Self.contained(entryPath, in: stagingFolder) else {
                throw LibraryError.escapedPath
            }
            return destinationURL
        }
        let store = PerArticleStateStore(cloudRoot: cloudFolder)
        let folderName = PerArticleStateStore.folderName(for: package.material.id)
        let itemFolderURL = store.itemFolder(for: package.material.id)
        if let original {
            let entry = ArticleEntry(package, delivery: folderName)
            guard let originalName = entry.originalName(pathExtension: original.pathExtension) else {
                throw LibraryError.cloudFolderMissing
            }
            let destination = cloudFolder.appending(path: "originals").appending(component: originalName)
            try CoordinatedFileIO.placeInCloud(original.file, at: destination)
        }
        try FileManager.default.createDirectory(at: itemFolderURL, withIntermediateDirectories: true)
        let stagedFiles = (try? FileManager.default.subpathsOfDirectory(atPath: stagingFolder.path)) ?? []
        for relativePath in stagedFiles {
            let sourceURL = stagingFolder.appending(path: relativePath)
            guard (try? sourceURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                continue
            }
            let targetURL = itemFolderURL.appending(path: relativePath)
            try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try CoordinatedFileIO.placeInCloud(sourceURL, at: targetURL)
        }
        let packageURL = itemFolderURL.appending(path: PerArticleStateStore.packageFileName)
        let packageData = try JSONEncoder().encode(package)
        try CoordinatedFileIO.writeAtomically(packageData, to: packageURL)
        return packageURL
    }

    public static func publishDelivery(
        _ archive: URL,
        in cloudFolder: URL,
        original: (file: URL, pathExtension: String)? = nil
    ) throws -> URL {
        let package = try DeliveryArchive(url: archive).unpack { (_: ImportPackage, _) in nil }
        let name = deliveryName(package.material.id)
        if let original {
            let entry = ArticleEntry(package, delivery: name)
            guard let originalName = entry.originalName(pathExtension: original.pathExtension) else {
                throw LibraryError.cloudFolderMissing
            }
            let destination = cloudFolder.appending(path: "originals").appending(component: originalName)
            try CoordinatedFileIO.placeInCloud(original.file, at: destination)
        }
        let destination = cloudFolder.appending(path: "deliveries").appending(path: name)
        try CoordinatedFileIO.placeInCloud(archive, at: destination)
        return destination
    }

    public func package(ofFile file: URL) throws -> ImportPackage {
        try .file(file)
    }

    public func applyBrowserCatalogIfChanged(from source: URL, into snapshot: LibrarySnapshot) async throws -> LibrarySnapshot? {
        let catalogURL = source.appending(path: "catalog.json")
        guard CloudFolder.contains(catalogURL) else {
            return nil
        }

        try await CloudFolder.download(catalogURL)
        guard let catalogData = try? Data(contentsOf: catalogURL) else {
            throw CloudFolderError.notDownloaded(count: 1, name: catalogURL.lastPathComponent)
        }

        let catalog: BrowserCatalog
        do {
            catalog = try decoder.decode(BrowserCatalog.self, from: catalogData)
        } catch let error as DecodingError {
            throw LibraryError.catalogMalformed("\(catalogData.count) bytes, \(describeCatalogError(error))")
        }

        guard catalog != snapshot.browserCatalog else {
            return nil
        }

        var updatedSnapshot = snapshot
        updatedSnapshot.retireAlbums(catalog.collections.map(\.name))
        updatedSnapshot.browserCatalog = catalog
        return updatedSnapshot
    }

    private func describeCatalogError(_ error: DecodingError) -> String {
        func formatCodingPath(_ codingPath: [CodingKey]) -> String {
            codingPath.map(\.stringValue).joined(separator: ".")
        }

        switch error {
        case let .keyNotFound(key, context):
            return "missing key \"\(key.stringValue)\" at \(formatCodingPath(context.codingPath))"
        case let .typeMismatch(_, context):
            return "wrong type at \(formatCodingPath(context.codingPath)): \(context.debugDescription)"
        case let .valueNotFound(_, context):
            return "missing value at \(formatCodingPath(context.codingPath))"
        case let .dataCorrupted(context):
            return "corrupt data at \(formatCodingPath(context.codingPath)): \(context.debugDescription)"
        @unknown default:
            return error.localizedDescription
        }
    }

    public func validateDelivery(_ archive: URL) throws {
        _ = try DeliveryArchive(url: archive).unpack { (_: ImportPackage, _: String) in nil }
    }

    public func prepareCloudDelivery(_ archive: URL) throws -> PreparedDelivery {
        let temporaryCoverURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: temporaryCoverURL)
        }

        var hasCover = false
        let package = try DeliveryArchive(url: archive).unpack { (package: ImportPackage, entryPath: String) in
            guard case let .articleFile(_, coverPath)? = package.cover, coverPath == entryPath else {
                return nil
            }
            hasCover = true
            return temporaryCoverURL
        }

        if hasCover {
            try ImageThumbnailer.writeThumbnail(of: temporaryCoverURL, to: Self.coverFile(root: root, materialID: package.material.id))
        }
        try writeSearchBody(package)

        return PreparedDelivery(
            package: package,
            deliveryName: archive.lastPathComponent,
            deliveredAt: Self.changeDate(of: archive)
        )
    }

    public func applyPreparedDelivery(_ prepared: PreparedDelivery, into snapshot: LibrarySnapshot) throws -> LibrarySnapshot {
        var updatedSnapshot = snapshot
        let replacedLinks = try updatedSnapshot.importPackage(
            prepared.package,
            at: .now,
            delivery: prepared.deliveryName,
            deliveredAt: prepared.deliveredAt
        )

        for entry in replacedLinks {
            try removeDelivery(of: entry)
        }
        updatedSnapshot.articleRevisions[prepared.package.material.id] = nil
        return updatedSnapshot
    }

    public func addCloudDelivery(_ archive: URL, into snapshot: LibrarySnapshot) throws -> LibrarySnapshot {
        let prepared = try prepareCloudDelivery(archive)
        return try applyPreparedDelivery(prepared, into: snapshot)
    }

    static func changeDate(of file: URL) -> Date? {
        PosixStatScanner.modificationDate(of: file)
    }

    public func prepareItemFolder(_ packageURL: URL) throws -> PreparedDelivery {
        let data = try CoordinatedFileIO.readData(at: packageURL)
        let package = try decoder.decode(ImportPackage.self, from: data)
        let itemFolderURL = packageURL.deletingLastPathComponent()
        try cacheDerivedArtifacts(for: package, in: itemFolderURL)
        return PreparedDelivery(
            package: package,
            deliveryName: itemFolderURL.lastPathComponent,
            deliveredAt: Self.changeDate(of: packageURL)
        )
    }

    private func cacheDerivedArtifacts(for package: ImportPackage, in itemFolderURL: URL) throws {
        if case let .articleFile(_, coverPath)? = package.cover {
            let coverSourceURL = itemFolderURL.appending(path: coverPath)
            if CloudFolder.isLocal(coverSourceURL) {
                try? ImageThumbnailer.writeThumbnail(of: coverSourceURL, to: Self.coverFile(root: root, materialID: package.material.id))
            }
        }
        try writeSearchBody(package)
    }

    public func changedItemFolders(
        in snapshot: LibrarySnapshot,
        scannedPackages: [ScannedPackageEntry]? = nil
    ) async throws -> (
        changed: [URL],
        pending: [URL],
        presentFolderNames: Set<String>
    ) {
        let packages: [ScannedPackageEntry]
        if let scannedPackages {
            packages = scannedPackages
        } else {
            packages = try scanItemPackages()
        }
        guard !packages.isEmpty else {
            return ([], [], [])
        }

        var deliveredAtByFolder: [String: Date?] = [:]
        for entry in snapshot.articles {
            let folderName = PerArticleStateStore.folderName(for: entry.material.id)
            deliveredAtByFolder[folderName] = entry.deliveredAt
        }
        var deletedAtByFolder: [String: Date] = [:]
        for (itemID, deletedDate) in snapshot.deletedAt where !itemID.hasPrefix("page:") {
            let folderName = PerArticleStateStore.folderName(for: itemID)
            if let existing = deletedAtByFolder[folderName] {
                deletedAtByFolder[folderName] = max(existing, deletedDate)
            } else {
                deletedAtByFolder[folderName] = deletedDate
            }
        }

        var changedURLs: [URL] = []
        var pendingURLs: [URL] = []
        var presentFolders: Set<String> = []

        for entry in packages {
            presentFolders.insert(entry.folderName)
            if entry.isPending {
                pendingURLs.append(entry.url)
                continue
            }
            guard let modified = entry.modified else {
                continue
            }
            if let deletedAtDate = deletedAtByFolder[entry.folderName], modified <= deletedAtDate {
                continue
            }
            switch deliveredAtByFolder[entry.folderName] {
            case let recordedAt??:
                if modified > recordedAt {
                    changedURLs.append(entry.url)
                }
            case .some(nil):
                continue
            case nil:
                changedURLs.append(entry.url)
            }
        }
        return (changedURLs, pendingURLs, presentFolders)
    }

    public func packageFileURL(of entry: ArticleEntry) -> URL? {
        guard let cloudFolder else {
            return nil
        }
        return PerArticleStateStore(cloudRoot: cloudFolder).packageFileURL(for: entry.material.id)
    }

    public nonisolated func itemFolder(of entry: ArticleEntry, in cloudFolder: URL?) -> URL {
        if let cloudFolder {
            let itemFolderURL = PerArticleStateStore(cloudRoot: cloudFolder).itemFolder(for: entry.material.id)
            if FileManager.default.fileExists(atPath: itemFolderURL.appending(path: PerArticleStateStore.packageFileName).path) {
                return itemFolderURL
            }
        }
        return cachedFolder(of: entry)
    }

    public nonisolated func cachedFolder(of entry: ArticleEntry) -> URL {
        cache.appending(path: "articles")
            .appending(path: Self.articleDirectory(root: root, materialID: entry.material.id).lastPathComponent)
            .appending(path: entry.textDigest, directoryHint: .isDirectory)
    }

    public func isUnpacked(_ entry: ArticleEntry) -> Bool {
        FileManager.default.fileExists(atPath: cachedFolder(of: entry).appending(path: Self.textName).path)
    }

    public func deliveryURL(of entry: ArticleEntry) -> URL? {
        guard let cloudFolder, let deliveryFilename = entry.delivery else {
            return nil
        }
        return cloudFolder.appending(path: "deliveries").appending(path: deliveryFilename)
    }

    public func openCloudArticle(_ entry: ArticleEntry) throws -> ImportPackage {
        if let packageURL = packageFileURL(of: entry),
           FileManager.default.fileExists(atPath: packageURL.path) {
            let package = try decoder.decode(ImportPackage.self, from: CoordinatedFileIO.readData(at: packageURL))
            if !FileManager.default.fileExists(atPath: searchURL(entry.material.id).path) {
                try writeSearchBody(package)
            }
            return package
        }

        let cachedArticleFolder = cachedFolder(of: entry)
        let textFileURL = cachedArticleFolder.appending(path: Self.textName)

        if !FileManager.default.fileExists(atPath: textFileURL.path) {
            guard let deliveryArchiveURL = deliveryURL(of: entry) else {
                throw LibraryError.cloudFolderMissing
            }
            let stagingFolder = cachedArticleFolder.appendingPathExtension("incoming")
            try? FileManager.default.removeItem(at: stagingFolder)

            let package = try DeliveryArchive(url: deliveryArchiveURL).unpack { (_: ImportPackage, entryPath: String) in
                guard let destinationURL = Self.contained(entryPath, in: stagingFolder) else {
                    throw LibraryError.escapedPath
                }
                return destinationURL
            }

            try FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: true)
            try encoder.encode(package).write(to: stagingFolder.appending(path: Self.textName))
            try? FileManager.default.removeItem(at: cachedArticleFolder)
            try FileManager.default.moveItem(at: stagingFolder, to: cachedArticleFolder)
        }

        let package = try decoder.decode(ImportPackage.self, from: Data(contentsOf: textFileURL))
        if !FileManager.default.fileExists(atPath: searchURL(entry.material.id).path) {
            try writeSearchBody(package)
        }
        return package
    }

    private func scanItemPackages() throws -> [ScannedPackageEntry] {
        guard let cloudFolder else {
            return []
        }
        let store = PerArticleStateStore(cloudRoot: cloudFolder)
        guard FileManager.default.fileExists(atPath: store.itemsDirectory.path) else {
            return []
        }
        let folderNames = try FileManager.default.contentsOfDirectory(atPath: store.itemsDirectory.path)
        return folderNames.compactMap { folderName in
            let folderURL = store.itemsDirectory.appending(path: folderName, directoryHint: .isDirectory)
            let packageURL = folderURL.appending(path: PerArticleStateStore.packageFileName)
            switch PosixStatScanner.inspectFile(
                at: packageURL,
                placeholderName: ".\(PerArticleStateStore.packageFileName).icloud",
                in: folderURL
            ) {
            case .missing:
                return nil
            case .pendingCloud:
                return ScannedPackageEntry(folderName: folderName, url: packageURL, modified: nil, isPending: true)
            case let .local(modified, _):
                return ScannedPackageEntry(folderName: folderName, url: packageURL, modified: modified, isPending: false)
            }
        }
    }
}

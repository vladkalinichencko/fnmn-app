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

    public func changedDeliveries(
        _ files: [URL],
        in snapshot: LibrarySnapshot
    ) async throws -> (deliveries: [URL], snapshot: LibrarySnapshot) {
        let deliveredAtByArchive = Dictionary(
            snapshot.articles.compactMap { entry in entry.delivery.map { ($0, entry.deliveredAt) } },
            uniquingKeysWith: { first, _ in first }
        )
        let deliveredAtByMaterial = Dictionary(
            snapshot.articles.compactMap { entry in
                entry.deliveredAt.map { (entry.material.id, $0) }
            },
            uniquingKeysWith: max
        )
        let deletedAtByArchive = Dictionary(
            snapshot.deletedAt.map { (Self.deliveryName($0.key), $0.value) },
            uniquingKeysWith: max
        )

        let changedArchives = files.filter { archiveURL in
            let changedAt = Self.changeDate(of: archiveURL)
            switch deliveredAtByArchive[archiveURL.lastPathComponent] {
            case let recordedAt??:
                return changedAt.map { $0 > recordedAt } ?? false
            case .some(nil):
                return false
            case nil:
                guard let deletedAtDate = deletedAtByArchive[archiveURL.lastPathComponent] else {
                    return Self.isNewDelivery(
                        archiveURL,
                        changedAt: changedAt,
                        deliveredAt: deliveredAtByMaterial,
                        deletedAt: snapshot.deletedAt
                    )
                }
                return changedAt.map { $0 > deletedAtDate } ?? false
            }
        }
        return (changedArchives, snapshot)
    }

    private static func isNewDelivery(
        _ file: URL,
        changedAt: Date?,
        deliveredAt: [String: Date],
        deletedAt: [String: Date]
    ) -> Bool {
        guard let materialHead = materialHead(in: file) else {
            return true
        }
        if let deletedAtDate = deletedAt[materialHead.id] {
            return changedAt.map { $0 > deletedAtDate } ?? false
        }
        if materialHead.id.hasPrefix("link:"),
           let sourcePageKey = materialHead.page,
           let deletedAtDate = deletedAt["page:\(sourcePageKey)"] {
            return changedAt.map { $0 > deletedAtDate } ?? false
        }
        guard let changedAt, let recordedDeliveredAt = deliveredAt[materialHead.id] else {
            return true
        }
        return changedAt > recordedDeliveredAt
    }

    private struct MaterialHead: Decodable {
        let id: String
        let sourceURL: String?
    }

    private static func materialHead(in archive: URL) -> (id: String, page: String?)? {
        guard let archiveHandle = try? FileHandle(forReadingFrom: archive),
              let tarHeader = read(archiveHandle, count: 512),
              tarHeader.count == 512 else {
            return nil
        }
        defer {
            try? archiveHandle.close()
        }

        var octalSizeDigits = ""
        for scalar in String(decoding: tarHeader[124..<136], as: UTF8.self).unicodeScalars {
            guard scalar.value >= 48, scalar.value <= 55 else {
                break
            }
            octalSizeDigits.unicodeScalars.append(scalar)
        }

        guard let packageByteCount = Int(octalSizeDigits, radix: 8),
              packageByteCount > 0,
              let packageData = read(archiveHandle, count: min(packageByteCount, 4 * 1024 * 1024)),
              let materialJSONSlice = materialSlice(packageData),
              let decodedHead = try? JSONDecoder().decode(MaterialHead.self, from: materialJSONSlice) else {
            return nil
        }
        return (decodedHead.id, decodedHead.sourceURL.map(SourceIndex.key))
    }

    private static func materialSlice(_ data: Data) -> Data? {
        let materialKey = Data("\"material\"".utf8)
        var searchRange = data.startIndex..<data.endIndex

        while let keyRange = data.range(of: materialKey, in: searchRange) {
            var byteIndex = keyRange.upperBound

            func skipWhitespace() {
                while byteIndex < data.endIndex,
                      data[byteIndex] == 0x20
                        || data[byteIndex] == 0x09
                        || data[byteIndex] == 0x0A
                        || data[byteIndex] == 0x0D {
                    byteIndex = data.index(after: byteIndex)
                }
            }

            skipWhitespace()
            guard byteIndex < data.endIndex, data[byteIndex] == 0x3A else {
                searchRange = keyRange.upperBound..<data.endIndex
                continue
            }

            byteIndex = data.index(after: byteIndex)
            skipWhitespace()
            guard byteIndex < data.endIndex, data[byteIndex] == 0x7B else {
                searchRange = keyRange.upperBound..<data.endIndex
                continue
            }

            let objectStartIndex = byteIndex
            var braceDepth = 0
            var inString = false
            var escaped = false

            while byteIndex < data.endIndex {
                let byte = data[byteIndex]
                if inString {
                    if escaped {
                        escaped = false
                    } else if byte == 0x5C {
                        escaped = true
                    } else if byte == 0x22 {
                        inString = false
                    }
                } else if byte == 0x22 {
                    inString = true
                } else if byte == 0x7B {
                    braceDepth += 1
                } else if byte == 0x7D {
                    braceDepth -= 1
                    if braceDepth == 0 {
                        return data[objectStartIndex...byteIndex]
                    }
                }
                byteIndex = data.index(after: byteIndex)
            }
            return nil
        }
        return nil
    }

    private static func read(_ handle: FileHandle, count: Int) -> Data? {
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            guard let chunkData = try? handle.read(upToCount: count - buffer.count), !chunkData.isEmpty else {
                break
            }
            buffer.append(chunkData)
        }
        return buffer.isEmpty ? nil : buffer
    }

    private static func changeDate(of file: URL) -> Date? {
        PosixStatScanner.modificationDate(of: file)
    }

    public func moveIntoCloud(_ snapshot: LibrarySnapshot) throws -> LibrarySnapshot {
        let cloudRoot = try requireCloudFolder()
        var updatedSnapshot = snapshot

        for entry in snapshot.articles where entry.delivery == nil {
            let materialID = entry.material.id
            let articleFolderURL = Self.articleFolder(
                root: root,
                materialID: materialID,
                revision: snapshot.articleRevisions[materialID]
            )
            let package = try decoder.decode(
                ImportPackage.self,
                from: Data(contentsOf: articleFolderURL.appending(path: Self.textName))
            )
            let attachmentFiles = try FileManager.default.subpathsOfDirectory(atPath: articleFolderURL.path)
                .filter { $0 != Self.textName && !$0.hasPrefix(".") }
                .map { (path: $0, source: articleFolderURL.appending(path: $0)) }
                .filter { (try? $0.source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }

            let temporaryArchiveURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".tar")
            defer {
                try? FileManager.default.removeItem(at: temporaryArchiveURL)
            }

            try DeliveryArchive.write(package, files: attachmentFiles, to: temporaryArchiveURL)
            let deliveryDestinationURL = cloudRoot
                .appending(path: "deliveries")
                .appending(path: Self.deliveryName(materialID))
            try CoordinatedFileIO.placeInCloud(temporaryArchiveURL, at: deliveryDestinationURL)
            updatedSnapshot = try addCloudDelivery(deliveryDestinationURL, into: updatedSnapshot)
        }

        let appBooksDirectory = root.appending(path: "books")
        if FileManager.default.fileExists(atPath: appBooksDirectory.path) {
            try FileManager.default.removeItem(at: appBooksDirectory)
        }

        let appVideosDirectory = root.appending(path: "videos")
        for (itemID, filename) in legacyVideoFiles {
            let legacyVideoURL = appVideosDirectory.appending(path: filename)
            guard let matchingEntry = updatedSnapshot.articles.first(where: { $0.material.id == itemID }),
                  FileManager.default.fileExists(atPath: legacyVideoURL.path) else {
                continue
            }
            try storeOriginal(legacyVideoURL, of: matchingEntry)
        }
        legacyVideoFiles = [:]
        if FileManager.default.fileExists(atPath: appVideosDirectory.path) {
            try FileManager.default.removeItem(at: appVideosDirectory)
        }

        try save(updatedSnapshot, previous: snapshot)

        let appArticlesDirectory = root.appending(path: "articles")
        if FileManager.default.fileExists(atPath: appArticlesDirectory.path) {
            try FileManager.default.removeItem(at: appArticlesDirectory)
        }
        return updatedSnapshot
    }

    public func holdsMaterialsInApp(_ snapshot: LibrarySnapshot) -> Bool {
        snapshot.articles.contains { $0.delivery == nil }
            || FileManager.default.fileExists(atPath: root.appending(path: "books").path)
            || FileManager.default.fileExists(atPath: root.appending(path: "videos").path)
    }

    private static func deliveryName(_ materialID: String) -> String {
        SHA256.hash(data: Data(materialID.utf8)).map { String(format: "%02x", $0) }.joined() + ".tar"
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

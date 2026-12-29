import CryptoKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

private struct Note: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let materialID: String
    let blockID: String?
    var text: String
}

public struct PreparedDelivery: Sendable {
    public let package: ImportPackage
    public let deliveryName: String
    public let deliveredAt: Date?

    public init(package: ImportPackage, deliveryName: String, deliveredAt: Date?) {
        self.package = package
        self.deliveryName = deliveryName
        self.deliveredAt = deliveredAt
    }
}

public actor LibraryFile {
    private struct UserState: Codable {
        var legacyProgress: ReadingProgress?
        var albums: [String] = []
        var placements: [String: [String]] = [:]
        var annotations: [Annotation] = []
        var legacyArchived: [String] = []
        var addedAt: [String: Date] = [:]
        var articleRevisions: [String: String] = [:]
        var deletedAt: [String: Date]?
        var titles: [String: String] = [:]
        var legacyVideoFiles: [String: String] = [:]
        var browserCatalog: BrowserCatalog?
        var legacyNotes: [Note] = []
        var legacyPackages: [ImportPackage]?

        enum CodingKeys: String, CodingKey {
            case albums, placements, annotations, archived, addedAt, articleRevisions, deletedAt, titles, videoFiles, browserCatalog
            case folders, highlights, notes, packages, positions, readThrough, readings
        }

        init(_ snapshot: LibrarySnapshot) {
            albums = snapshot.albums
            placements = snapshot.placements
            annotations = snapshot.annotations
            addedAt = snapshot.addedAt
            articleRevisions = snapshot.articleRevisions
            deletedAt = snapshot.deletedAt
            titles = snapshot.titles
            browserCatalog = snapshot.browserCatalog
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if container.contains(.positions) || container.contains(.readThrough) || container.contains(.readings) {
                var progress = ReadingProgress()
                progress.positions = try container.decodeIfPresent([String: ReadingPosition].self, forKey: .positions) ?? [:]
                progress.readThrough = try container.decodeIfPresent([String: Int].self, forKey: .readThrough) ?? [:]
                progress.readings = try container.decodeIfPresent([String: MaterialReading].self, forKey: .readings) ?? [:]
                legacyProgress = progress
            }
            albums = try container.decodeIfPresent([String].self, forKey: .albums)
                ?? container.decodeIfPresent([String].self, forKey: .folders) ?? []
            placements = try container.decodeIfPresent([String: [String]].self, forKey: .placements) ?? [:]
            annotations = try container.decodeIfPresent(StoredAnnotations.self, forKey: .annotations)?.records
                ?? container.decodeIfPresent(StoredAnnotations.self, forKey: .highlights)?.records ?? []
            legacyArchived = try container.decodeIfPresent([String].self, forKey: .archived) ?? []
            addedAt = try container.decodeIfPresent([String: Date].self, forKey: .addedAt) ?? [:]
            articleRevisions = try container.decodeIfPresent([String: String].self, forKey: .articleRevisions) ?? [:]
            deletedAt = try container.decodeIfPresent([String: Date].self, forKey: .deletedAt)
            titles = try container.decodeIfPresent([String: String].self, forKey: .titles) ?? [:]
            legacyVideoFiles = try container.decodeIfPresent([String: String].self, forKey: .videoFiles) ?? [:]
            browserCatalog = try container.decodeIfPresent(BrowserCatalog.self, forKey: .browserCatalog)
            legacyNotes = try container.decodeIfPresent([Note].self, forKey: .notes) ?? []
            legacyPackages = try container.decodeIfPresent([ImportPackage].self, forKey: .packages)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(albums, forKey: .albums)
            try container.encode(placements, forKey: .placements)
            try container.encode(annotations, forKey: .annotations)
            try container.encode(addedAt, forKey: .addedAt)
            try container.encode(articleRevisions, forKey: .articleRevisions)
            try container.encodeIfPresent(deletedAt, forKey: .deletedAt)
            if !titles.isEmpty {
                try container.encode(titles, forKey: .titles)
            }
            if !legacyVideoFiles.isEmpty {
                try container.encode(legacyVideoFiles, forKey: .videoFiles)
            }
            try container.encodeIfPresent(browserCatalog, forKey: .browserCatalog)
        }

        func apply(to snapshot: inout LibrarySnapshot) {
            snapshot.albums = albums
            snapshot.placements = placements
            snapshot.annotations = annotations
            snapshot.addedAt = addedAt
            snapshot.articleRevisions = articleRevisions
            snapshot.deletedAt = deletedAt ?? [:]
            snapshot.titles = titles
            snapshot.browserCatalog = browserCatalog
        }
    }

    private struct CachedArticleState: Sendable {
        let modified: Date
        let size: Int
        let state: PerArticleState
    }

    private struct CachedCollections: Sendable {
        let modified: Date
        let size: Int
        let index: CollectionsIndex
    }

    public struct ScannedPackageEntry: Equatable, Sendable {
        public let folderName: String
        public let url: URL
        public let modified: Date?
        public let isPending: Bool

        public init(folderName: String, url: URL, modified: Date?, isPending: Bool) {
            self.folderName = folderName
            self.url = url
            self.modified = modified
            self.isPending = isPending
        }
    }

    public struct ItemsFolderScan: Sendable {
        public let states: [String: PerArticleState]
        public let collections: CollectionsIndex
        public let waiting: Int
        public let packages: [ScannedPackageEntry]
    }

    private struct ScannedArticleStates: Sendable {
        let states: [String: PerArticleState]
        let updatedStates: [URL: CachedArticleState]
        let collections: CollectionsIndex
        let updatedCollections: CachedCollections?
        let waiting: Int
        let packages: [ScannedPackageEntry]
    }

    private enum DiskFileStatus: Equatable {
        case missing
        case pendingCloud
        case local(modified: Date, size: Int)
    }

    private nonisolated static func inspectFile(
        at url: URL,
        placeholderName: String,
        in folderURL: URL,
        statBuffer: inout stat
    ) -> DiskFileStatus {
        if lstat(url.path, &statBuffer) != 0 {
            let placeholderURL = folderURL.appending(path: placeholderName)
            return FileManager.default.fileExists(atPath: placeholderURL.path) ? .pendingCloud : .missing
        }
        if (statBuffer.st_flags & UInt32(SF_DATALESS)) != 0 {
            return .pendingCloud
        }
        let modified = Date(
            timeIntervalSince1970: Double(statBuffer.st_mtimespec.tv_sec)
                + Double(statBuffer.st_mtimespec.tv_nsec) / 1_000_000_000
        )
        return .local(modified: modified, size: Int(statBuffer.st_size))
    }

    public nonisolated let root: URL
    public nonisolated let cache: URL
    public private(set) var cloudFolder: URL?
    public private(set) var corruptPackageNames: [String] = []
    private var legacyVideoFiles: [String: String] = [:]
    private var auditEvents: [URL: (modified: Date, size: Int, events: [JournalEvent])] = [:]
    private var cachedArticleStates: [URL: CachedArticleState] = [:]
    private var cachedCollections: CachedCollections?
    private var stateCacheVersion = 0
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(url: URL, cache: URL? = nil) {
        root = url
        self.cache = cache ?? url.appending(path: "cache")
    }

    public func useCloudFolder(_ folder: URL?) {
        if cloudFolder != folder {
            cachedArticleStates = [:]
            cachedCollections = nil
            stateCacheVersion += 1
        }
        cloudFolder = folder
    }

    private func requireCloudFolder() throws -> URL {
        guard let cloudFolder else {
            throw LibraryError.cloudFolderMissing
        }
        return cloudFolder
    }

    private var stateURL: URL {
        root.appending(path: "state.json")
    }

    private var articlesURL: URL {
        root.appending(path: "articles.json")
    }

    private var searchFolder: URL {
        root.appending(path: "search")
    }

    public nonisolated var searchIndexURL: URL {
        root.appending(path: "search/index.sqlite")
    }

    private var packagesURL: URL {
        root.appending(path: "packages.json")
    }

    private var progressURL: URL {
        root.appending(path: "progress.json")
    }

    private static let textName = "text.json"

    public func load() throws -> (catalog: LibrarySnapshot, progress: ReadingProgress) {
        var snapshot = LibrarySnapshot()
        var legacyNotes: [Note] = []
        var legacyPackages: [ImportPackage]?
        var legacyProgress: ReadingProgress?

        var legacyArchived: [String] = []

        if FileManager.default.fileExists(atPath: stateURL.path) {
            let state = try decoder.decode(UserState.self, from: Data(contentsOf: stateURL))
            state.apply(to: &snapshot)
            legacyArchived = state.legacyArchived
            legacyNotes = state.legacyNotes
            legacyPackages = state.legacyPackages
            legacyProgress = state.legacyProgress
            legacyVideoFiles = state.legacyVideoFiles
        }

        corruptPackageNames = []
        var migratedPackages: [ImportPackage] = []
        if FileManager.default.fileExists(atPath: articlesURL.path) {
            snapshot.articles = try decoder.decode([ArticleEntry].self, from: Data(contentsOf: articlesURL))
        } else if FileManager.default.fileExists(atPath: packagesURL.path) {
            migratedPackages = try decoder.decode([ImportPackage].self, from: Data(contentsOf: packagesURL))
        } else if let legacyPackages {
            migratedPackages = legacyPackages
        } else {
            migratedPackages = readLegacyPackages()
        }

        for package in migratedPackages {
            try writeText(package, revision: snapshot.articleRevisions[package.material.id])
        }
        snapshot.articles.append(contentsOf: migratedPackages.map { ArticleEntry($0) })
        if !migratedPackages.isEmpty {
            try sweepArticleRevisions(snapshot)
        }

        let foldedNotes = absorbLegacyNotes(legacyNotes, into: &snapshot)
        let hasStoredProgress = FileManager.default.fileExists(atPath: progressURL.path)
        var progress = hasStoredProgress
            ? try decoder.decode(ReadingProgress.self, from: Data(contentsOf: progressURL))
            : legacyProgress ?? ReadingProgress()
        let foldedPlaces = absorbLegacyArticlePositions(into: &progress, packages: migratedPackages)
        var foldedArchived = false
        for itemID in legacyArchived where progress.readings[itemID]?.isRead != true {
            progress.readings[itemID, default: MaterialReading()].isRead = true
            foldedArchived = true
        }

        if foldedPlaces || foldedArchived || (!hasStoredProgress && legacyProgress != nil) {
            try saveProgress(progress)
        }
        if !migratedPackages.isEmpty || foldedNotes || foldedArchived || legacyProgress != nil {
            try save(snapshot)
        }
        if FileManager.default.fileExists(atPath: packagesURL.path) {
            try FileManager.default.removeItem(at: packagesURL)
        }

        let legacyFolder = root.appending(path: "packages")
        if corruptPackageNames.isEmpty, FileManager.default.fileExists(atPath: legacyFolder.path) {
            try FileManager.default.removeItem(at: legacyFolder)
        }
        for obsoleteFileName in ["sync.json", "digests.json"] {
            let obsoleteURL = root.appending(path: obsoleteFileName)
            if FileManager.default.fileExists(atPath: obsoleteURL.path) {
                try? FileManager.default.removeItem(at: obsoleteURL)
            }
        }
        return (snapshot, progress)
    }

    public func saveProgress(_ progress: ReadingProgress) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try encoder.encode(progress).write(to: progressURL, options: .atomic)
    }

    public func save(_ snapshot: LibrarySnapshot, previous: LibrarySnapshot? = nil) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if previous?.articles != snapshot.articles {
            try encoder.encode(snapshot.articles).write(to: articlesURL, options: .atomic)
        }

        var state = UserState(snapshot)
        state.legacyVideoFiles = legacyVideoFiles
        try encoder.encode(state).write(to: stateURL, options: .atomic)

        guard let previous else {
            return
        }
        if previous.articles != snapshot.articles || previous.articleRevisions != snapshot.articleRevisions {
            try sweepArticleRevisions(snapshot)
        }
    }

    public func storeOriginal(_ file: URL, of entry: ArticleEntry) throws {
        guard let originalFilename = entry.originalName(pathExtension: file.pathExtension) else {
            throw LibraryError.cloudFolderMissing
        }
        let destinationURL = try requireCloudFolder().appending(path: "originals").appending(path: originalFilename)
        try Self.placeInCloud(file, at: destinationURL)
    }

    public func removeOriginal(_ file: URL) throws {
        var coordinationError: NSError?
        var deletionError: Error?
        NSFileCoordinator().coordinate(
            writingItemAt: file,
            options: .forDeleting,
            error: &coordinationError
        ) { coordinatedURL in
            do {
                try FileManager.default.removeItem(at: coordinatedURL)
            } catch {
                deletionError = error
            }
        }
        if let error = coordinationError ?? deletionError {
            throw error
        }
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
                }
            }
        }
        guard let archiveURL = deliveryURL(of: entry) else {
            return
        }
        do {
            try removeOriginal(archiveURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
        }
    }

    public func storeMade(
        _ package: ImportPackage,
        into snapshot: LibrarySnapshot,
        original: URL? = nil
    ) throws -> LibrarySnapshot {
        let archiveURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".tar")
        defer { try? FileManager.default.removeItem(at: archiveURL) }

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
        defer { try? FileManager.default.removeItem(at: stagingFolder) }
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
            try placeInCloud(original.file, at: destination)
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
            try placeInCloud(sourceURL, at: targetURL)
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
            try placeInCloud(original.file, at: destination)
        }
        let destination = cloudFolder.appending(path: "deliveries").appending(path: name)
        try placeInCloud(archive, at: destination)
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
        defer { try? FileManager.default.removeItem(at: temporaryCoverURL) }

        var hasCover = false
        let package = try DeliveryArchive(url: archive).unpack { (package: ImportPackage, entryPath: String) in
            guard case let .articleFile(_, coverPath)? = package.cover, coverPath == entryPath else {
                return nil
            }
            hasCover = true
            return temporaryCoverURL
        }

        if hasCover {
            try writeThumbnail(of: temporaryCoverURL, to: Self.coverFile(root: root, materialID: package.material.id))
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
        defer { try? archiveHandle.close() }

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
        var fileStat = stat()
        guard lstat(file.path, &fileStat) == 0 else {
            return nil
        }
        return Date(
            timeIntervalSince1970: Double(fileStat.st_mtimespec.tv_sec)
                + Double(fileStat.st_mtimespec.tv_nsec) / 1_000_000_000
        )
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
            defer { try? FileManager.default.removeItem(at: temporaryArchiveURL) }

            try DeliveryArchive.write(package, files: attachmentFiles, to: temporaryArchiveURL)
            let deliveryDestinationURL = cloudRoot
                .appending(path: "deliveries")
                .appending(path: Self.deliveryName(materialID))
            try Self.placeInCloud(temporaryArchiveURL, at: deliveryDestinationURL)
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
                try? writeThumbnail(of: coverSourceURL, to: Self.coverFile(root: root, materialID: package.material.id))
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
            guard let cloudFolder else {
                return ([], [], [])
            }
            let store = PerArticleStateStore(cloudRoot: cloudFolder)
            guard FileManager.default.fileExists(atPath: store.itemsDirectory.path) else {
                return ([], [], [])
            }
            let folderNames = try FileManager.default.contentsOfDirectory(atPath: store.itemsDirectory.path)
            var statBuffer = stat()
            packages = folderNames.compactMap { folderName in
                let folderURL = store.itemsDirectory.appending(path: folderName, directoryHint: .isDirectory)
                let packageURL = folderURL.appending(path: PerArticleStateStore.packageFileName)
                switch Self.inspectFile(
                    at: packageURL,
                    placeholderName: ".\(PerArticleStateStore.packageFileName).icloud",
                    in: folderURL,
                    statBuffer: &statBuffer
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

    public func searchManifestSignature() -> String? {
        let searchFiles: [URL]
        do {
            searchFiles = try FileManager.default.contentsOfDirectory(
                at: searchFolder,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
            )
        } catch CocoaError.fileReadNoSuchFile {
            return SHA256.hash(data: Data()).map { String(format: "%02x", $0) }.joined()
        } catch {
            return nil
        }
        var hasher = SHA256()
        let jsonFiles = searchFiles
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for searchFileURL in jsonFiles {
            let values = try? searchFileURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let modified = values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
            let fileSize = values?.fileSize ?? 0
            let line = "\(searchFileURL.lastPathComponent)|\(modified)|\(fileSize)\n"
            hasher.update(data: Data(line.utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func searchBodyURLs() -> (urls: [URL], incomplete: Bool) {
        let searchFiles: [URL]
        do {
            searchFiles = try FileManager.default.contentsOfDirectory(at: searchFolder, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return ([], false)
        } catch {
            return ([], true)
        }
        let sorted = searchFiles
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return (sorted, false)
    }

    public func loadSearchBody(at url: URL) -> SearchBody? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? decoder.decode(SearchBody.self, from: data)
    }

    public func searchBodies(in library: LibraryQueries) -> (bodies: [String: SearchBody], incomplete: Bool) {
        let searchFiles: [URL]
        do {
            searchFiles = try FileManager.default.contentsOfDirectory(at: searchFolder, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return ([:], false)
        } catch {
            return ([:], true)
        }
        var incomplete = false
        var bodiesByMaterialID: [String: SearchBody] = [:]
        for searchFileURL in searchFiles where searchFileURL.pathExtension == "json" {
            guard let searchBody = try? decoder.decode(SearchBody.self, from: Data(contentsOf: searchFileURL)) else {
                incomplete = true
                continue
            }
            if library.item(searchBody.materialID) != nil {
                bodiesByMaterialID[searchBody.materialID] = searchBody
            }
        }
        return (bodiesByMaterialID, incomplete)
    }

    public func removeSearchBody(_ materialID: String) {
        try? FileManager.default.removeItem(at: searchURL(materialID))
    }

    public func hasSearchBody(_ materialID: String) -> Bool {
        FileManager.default.fileExists(atPath: searchURL(materialID).path)
    }

    public func indexSearchBody(of entry: ArticleEntry) throws {
        guard entry.material.kind.hasSearchableBody else {
            return
        }
        guard !hasSearchBody(entry.material.id) else {
            return
        }
        if let packageURL = packageFileURL(of: entry),
           FileManager.default.fileExists(atPath: packageURL.path),
           CloudFolder.isLocal(packageURL) {
            let package = try decoder.decode(ImportPackage.self, from: CoordinatedFileIO.readData(at: packageURL))
            try writeSearchBody(package)
            return
        }
        let cachedTextFile = cachedFolder(of: entry).appending(path: Self.textName)
        if FileManager.default.fileExists(atPath: cachedTextFile.path) {
            let package = try decoder.decode(ImportPackage.self, from: Data(contentsOf: cachedTextFile))
            try writeSearchBody(package)
            return
        }
        guard let deliveryArchiveURL = deliveryURL(of: entry) else {
            throw LibraryError.cloudFolderMissing
        }
        let package = try DeliveryArchive(url: deliveryArchiveURL).unpack { (_: ImportPackage, _: String) in
            nil
        }
        try writeSearchBody(package)
    }

    private func writeSearchBody(_ package: ImportPackage) throws {
        guard package.material.kind.hasSearchableBody else {
            return
        }
        try FileManager.default.createDirectory(at: searchFolder, withIntermediateDirectories: true)
        try encoder.encode(SearchBody(package)).write(to: searchURL(package.material.id), options: .atomic)
    }

    private func searchURL(_ materialID: String) -> URL {
        searchFolder.appending(
            path: SHA256.hash(data: Data(materialID.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
        )
    }

    private func stateStore() -> PerArticleStateStore? {
        cloudFolder.map(PerArticleStateStore.init(cloudRoot:))
    }

    public func migrateLegacyStateIfNeeded(snapshot: LibrarySnapshot, progress: ReadingProgress) throws {
        guard let store = stateStore() else {
            return
        }
        if (!snapshot.articles.isEmpty || !snapshot.albums.isEmpty || !snapshot.annotations.isEmpty || !snapshot.deletedAt.isEmpty),
           try store.allStateFiles().isEmpty {
            _ = try PerArticleStateMigration.migrate(snapshot: snapshot, progress: progress, into: store.cloudRoot)
            return
        }
        _ = try PerArticleStateMigration.backfillDeletedTombstones(from: snapshot, into: store.cloudRoot)
    }

    public func backfillNewerLocalProgress(
        from progress: ReadingProgress,
        states: [String: PerArticleState],
        snapshot: LibrarySnapshot
    ) throws -> Int {
        guard let store = stateStore() else {
            return 0
        }
        var updatedCount = 0
        for (itemID, reading) in progress.readings where snapshot.deletedAt[itemID] == nil {
            guard let localOpened = reading.openedAt else {
                continue
            }
            let remote = states[itemID]
            guard remote?.resetAt == nil else {
                continue
            }
            let remoteOpened = remote?.lastOpenedUpdatedAt ?? remote?.lastOpened ?? .distantPast
            let remotePosition = remote?.positionUpdatedAt ?? .distantPast
            guard localOpened > max(remoteOpened, remotePosition) else {
                continue
            }
            let position = progress.positions[itemID]
            let readingLine = progress.lines[itemID]
            let readThrough = progress.readThrough[itemID]
            guard position != nil || reading.progress != nil || readingLine != nil || readThrough != nil else {
                continue
            }
            var state = PerArticleState(itemID: itemID, addedAt: snapshot.addedAt[itemID])
            state.lastOpened = localOpened
            state.lastOpenedUpdatedAt = localOpened
            if let position {
                state.position = position
                state.progress = reading.progress
                state.positionUpdatedAt = localOpened
            } else if let progressValue = reading.progress {
                state.progress = progressValue
                state.positionUpdatedAt = localOpened
            }
            if let readThrough {
                state.readThrough = readThrough
                state.readThroughUpdatedAt = localOpened
            }
            if let readingLine {
                state.readingLine = readingLine
                state.readingLineUpdatedAt = localOpened
            }
            if reading.isRead {
                state.isRead = true
                state.isReadUpdatedAt = localOpened
            }
            invalidateStateCache(at: store.stateFileURL(for: itemID))
            try store.writeState(state)
            updatedCount += 1
        }
        return updatedCount
    }

    public func persistProgress(
        _ progress: ReadingProgress,
        changes: [String: [(ProgressChange, Date)]],
        snapshot: LibrarySnapshot
    ) throws {
        try saveProgress(progress)
        guard let store = stateStore() else {
            return
        }
        for (itemID, itemChanges) in changes where snapshot.deletedAt[itemID] == nil {
            var state = PerArticleState(itemID: itemID, addedAt: snapshot.addedAt[itemID])
            for (change, date) in itemChanges {
                applyProgressChange(change, at: date, to: &state)
            }
            invalidateStateCache(at: store.stateFileURL(for: itemID))
            try store.writeState(state)
        }
    }

    private func applyProgressChange(_ change: ProgressChange, at date: Date, to state: inout PerArticleState) {
        switch change {
        case .open:
            state.lastOpened = date
            state.lastOpenedUpdatedAt = date
        case let .setRead(isRead, _):
            state.isRead = isRead
            state.isReadUpdatedAt = date
        case let .savePosition(position, _, progressValue):
            state.position = position
            state.progress = progressValue
            state.positionUpdatedAt = date
        case let .readThrough(piece, _):
            state.readThrough = piece
            state.readThroughUpdatedAt = date
        case let .line(readingLine, _):
            state.readingLine = readingLine
            state.readingLineUpdatedAt = date
        case let .fold(headings, _):
            state.folded = headings
            state.foldedUpdatedAt = date
        case .reset:
            state.position = nil
            state.progress = nil
            state.readThrough = nil
            state.readingLine = nil
            state.lastOpened = nil
            state.isRead = false
            state.resetAt = date
        case .openGroup, .forget, .restart:
            break
        }
    }

    public func persistChange(
        _ change: LibraryChange,
        previous: LibrarySnapshot,
        snapshot: LibrarySnapshot,
        at date: Date
    ) throws {
        guard let store = stateStore() else {
            return
        }

        func delta(_ itemID: String) -> PerArticleState {
            PerArticleState(itemID: itemID, addedAt: snapshot.addedAt[itemID])
        }

        func persistAnnotations(_ itemID: String) throws {
            var state = delta(itemID)
            state.annotations = snapshot.annotations.filter { $0.materialID == itemID }
            let present = Set(state.annotations.map(\.id))
            for old in previous.annotations where old.materialID == itemID && !present.contains(old.id) {
                state.deletedAnnotationTimestamps[old.id] = date
            }
            invalidateStateCache(at: store.stateFileURL(for: itemID))
            try store.writeState(state)
        }

        switch change {
        case let .mark(_, target), let .unmark(_, target), let .note(_, target):
            try persistAnnotations(target.materialID)
        case let .removeAnnotation(annotationID):
            if let removed = previous.annotations.first(where: { $0.id == annotationID }) {
                try persistAnnotations(removed.materialID)
            }
        case let .renameMaterial(itemID, _):
            var state = delta(itemID)
            state.customTitle = snapshot.titles[itemID]
            state.customTitleUpdatedAt = date
            invalidateStateCache(at: store.stateFileURL(for: itemID))
            try store.writeState(state)
        case let .delete(itemID):
            invalidateStateCache(at: store.stateFileURL(for: itemID))
            try store.writeState(PerArticleState(itemID: itemID, deletedAt: date))
        case .createCollection, .renameCollection, .deleteCollection, .addToCollection, .removeFromCollection:
            if previous.albums != snapshot.albums {
                var index = CollectionsIndex()
                for name in previous.albums where !snapshot.albums.contains(name) {
                    index.delete(name, at: date)
                }
                for name in snapshot.albums where !previous.albums.contains(name) {
                    index.upsert(name, at: date)
                }
                invalidateCollectionsCache()
                try store.writeCollections(index)
            }
            for (itemID, names) in snapshot.placements where previous.placements[itemID] != names {
                var state = delta(itemID)
                state.collections = names
                state.collectionsUpdatedAt = date
                invalidateStateCache(at: store.stateFileURL(for: itemID))
                try store.writeState(state)
            }
        }
    }

    private func invalidateStateCache(at url: URL) {
        cachedArticleStates[url] = nil
        stateCacheVersion += 1
    }

    private func invalidateCollectionsCache() {
        cachedCollections = nil
        stateCacheVersion += 1
    }

    public func scanItemsFolder() async throws -> ItemsFolderScan {
        guard let cloudRoot = cloudFolder else {
            return ItemsFolderScan(states: [:], collections: CollectionsIndex(), waiting: 0, packages: [])
        }
        let cachedStates = cachedArticleStates
        let cachedIndex = cachedCollections
        let startVersion = stateCacheVersion
        let scanned = try await Task.detached(priority: .utility) {
            try await Self.scanPerArticleStates(
                cloudRoot: cloudRoot,
                cachedStates: cachedStates,
                cachedCollections: cachedIndex
            )
        }.value
        if stateCacheVersion == startVersion {
            cachedArticleStates = scanned.updatedStates
            cachedCollections = scanned.updatedCollections
        }
        return ItemsFolderScan(
            states: scanned.states,
            collections: scanned.collections,
            waiting: scanned.waiting,
            packages: scanned.packages
        )
    }

    public func readPerArticleStatesAndCollections() async throws -> (
        states: [String: PerArticleState],
        collections: CollectionsIndex,
        waiting: Int
    ) {
        let scanned = try await scanItemsFolder()
        return (scanned.states, scanned.collections, scanned.waiting)
    }

    private nonisolated static func scanPerArticleStates(
        cloudRoot: URL,
        cachedStates: [URL: CachedArticleState],
        cachedCollections: CachedCollections?
    ) async throws -> ScannedArticleStates {
        let store = PerArticleStateStore(cloudRoot: cloudRoot)
        let resourceKeys: Set<URLResourceKey> = [
            .contentModificationDateKey,
            .fileSizeKey,
            .ubiquitousItemHasUnresolvedConflictsKey
        ]
        var waitingCount = 0
        var statesByID: [String: PerArticleState] = [:]
        var updatedStates: [URL: CachedArticleState] = [:]
        var packages: [ScannedPackageEntry] = []
        let itemsPath = store.itemsDirectory.path
        let folderNames = (try? FileManager.default.contentsOfDirectory(atPath: itemsPath)) ?? []
        let conflictKeys: Set<URLResourceKey> = [.ubiquitousItemHasUnresolvedConflictsKey]
        let stateDecoder = JSONDecoder()
        let uncachedConflictURLs = await Self.unresolvedConflictURLs(in: cloudRoot)
        var fileStat = stat()

        for folderName in folderNames {
            let folderURL = store.itemsDirectory.appending(path: folderName, directoryHint: .isDirectory)
            let packageURL = folderURL.appending(path: PerArticleStateStore.packageFileName)
            switch Self.inspectFile(
                at: packageURL,
                placeholderName: ".\(PerArticleStateStore.packageFileName).icloud",
                in: folderURL,
                statBuffer: &fileStat
            ) {
            case .missing:
                break
            case .pendingCloud:
                packages.append(ScannedPackageEntry(folderName: folderName, url: packageURL, modified: nil, isPending: true))
            case let .local(modified, _):
                packages.append(ScannedPackageEntry(folderName: folderName, url: packageURL, modified: modified, isPending: false))
            }

            let stateURL = folderURL.appending(path: "state.json")
            let stateStatus = Self.inspectFile(
                at: stateURL,
                placeholderName: ".state.json.icloud",
                in: folderURL,
                statBuffer: &fileStat
            )
            let modified: Date
            let size: Int
            switch stateStatus {
            case .missing:
                continue
            case .pendingCloud:
                try? await CloudFolder.requestDownload(stateURL)
                waitingCount += 1
                continue
            case let .local(fileModified, fileSize):
                modified = fileModified
                size = fileSize
            }

            let loadedState: PerArticleState?
            let hasCommonDuplicate = PerArticleStateStore.hasCommonDuplicateSibling(for: stateURL)

            if !hasCommonDuplicate,
               let cached = cachedStates[stateURL],
               cached.modified == modified,
               cached.size == size {
                loadedState = cached.state
                updatedStates[stateURL] = cached
            } else {
                let hasConflicts: Bool
                if hasCommonDuplicate || !PerArticleStateStore.duplicateConflictURLs(for: stateURL).isEmpty {
                    hasConflicts = true
                } else if let uncachedConflictURLs {
                    hasConflicts = uncachedConflictURLs.contains(stateURL.standardizedFileURL)
                } else {
                    hasConflicts = (try? stateURL.resourceValues(forKeys: conflictKeys))?.ubiquitousItemHasUnresolvedConflicts == true
                }
                if hasConflicts {
                    loadedState = try store.readState(at: stateURL)
                } else {
                    loadedState = try store.readStateFast(at: stateURL, decoder: stateDecoder)
                    if let loadedState {
                        updatedStates[stateURL] = CachedArticleState(modified: modified, size: size, state: loadedState)
                    }
                }
            }
            if let loadedState {
                if let existing = statesByID[loadedState.itemID] {
                    statesByID[loadedState.itemID] = PerArticleState.merged(existing, with: loadedState)
                } else {
                    statesByID[loadedState.itemID] = loadedState
                }
            }
        }

        var collections = CollectionsIndex()
        var updatedCollections = cachedCollections
        let collectionsURL = store.collectionsFileURL
        if CloudFolder.contains(collectionsURL) {
            if CloudFolder.isLocal(collectionsURL) {
                let values = try? collectionsURL.resourceValues(forKeys: resourceKeys)
                let hasCommonDuplicate = PerArticleStateStore.hasCommonDuplicateSibling(for: collectionsURL)
                let hasConflicts = hasCommonDuplicate
                    || values?.ubiquitousItemHasUnresolvedConflicts == true
                    || !PerArticleStateStore.duplicateConflictURLs(for: collectionsURL).isEmpty
                let modified = values?.contentModificationDate
                let size = values?.fileSize
                if !hasConflicts,
                   let modified,
                   let size,
                   let cachedCollections,
                   cachedCollections.modified == modified,
                   cachedCollections.size == size {
                    collections = cachedCollections.index
                } else {
                    collections = try store.readCollections()
                    if !hasConflicts, let modified, let size {
                        updatedCollections = CachedCollections(modified: modified, size: size, index: collections)
                    } else {
                        updatedCollections = nil
                    }
                }
            } else {
                try? await CloudFolder.requestDownload(collectionsURL)
                waitingCount += 1
            }
        } else {
            updatedCollections = nil
        }

        return ScannedArticleStates(
            states: statesByID,
            updatedStates: updatedStates,
            collections: collections,
            updatedCollections: updatedCollections,
            waiting: waitingCount,
            packages: packages
        )
    }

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

    private nonisolated static func unresolvedConflictURLs(in cloudRoot: URL) async -> Set<URL>? {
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
                        var conflicted = Set<URL>()
                        for index in 0..<self.query.resultCount {
                            if let item = self.query.result(at: index) as? NSMetadataItem,
                               let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL {
                                conflicted.insert(url.standardizedFileURL)
                            }
                        }
                        self.finish(with: conflicted)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.finish(with: nil)
                }
                query.start()
            }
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
    private static func queryUnresolvedConflicts(scope: ConflictScope) async -> Set<URL>? {
        await ConflictQueryBox().run(scope: scope.value)
    }

    public func runPassiveJournalAudit(
        states: [String: PerArticleState]
    ) async -> [JournalContradiction] {
        guard let journalDirectory = journalFolder(),
              let journalFiles = try? await CloudFolder.files(in: journalDirectory, withExtension: "jsonl") else {
            return []
        }
        var recentEvents: [JournalEvent] = []
        let files = journalFiles.filter { !$0.lastPathComponent.hasSuffix(".reading.jsonl") && CloudFolder.isLocal($0) }
        let existing = Set(files)
        auditEvents = auditEvents.filter { existing.contains($0.key) }
        for file in files {
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate, let size = values.fileSize else {
                continue
            }
            if let cached = auditEvents[file], cached.modified == modified, cached.size == size {
                recentEvents.append(contentsOf: cached.events)
            } else if let events = try? readJournal(file) {
                let reduced = compacted(events)
                auditEvents[file] = (modified, size, reduced)
                recentEvents.append(contentsOf: reduced)
            }
        }
        let contradictions = JournalAudit.detectContradictions(events: recentEvents, states: states)
        try? JournalAudit.writeLog(contradictions, to: root.appending(path: "contradictions.log"))
        return contradictions
    }

    public func journalFolder() -> URL? {
        cloudFolder?.appending(path: "state", directoryHint: .isDirectory)
    }

    public func appendReadingMode(_ event: ReadingModeEvent, device: String) throws {
        let folder = journalFolder() ?? root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line = try JSONLines.line(event, encoder: encoder)
        try JSONLines.append(line, to: folder.appending(path: "\(device).reading.jsonl"))
    }

    public func readingModes(device: String) throws -> [ReadingModeEvent] {
        let folder = journalFolder() ?? root
        let url = folder.appending(path: "\(device).reading.jsonl")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        return text.split(separator: "\n").compactMap { try? decoder.decode(ReadingModeEvent.self, from: Data($0.utf8)) }
    }

    public func appendJournal(_ events: [JournalEvent], device: String, compactingAfter limit: Int = 2000) async throws {
        guard let journalDirectory = journalFolder(), !events.isEmpty else {
            return
        }
        try FileManager.default.createDirectory(at: journalDirectory, withIntermediateDirectories: true)

        let journalFileURL = await ownJournal(of: device, in: journalDirectory)
        try coordinatedWrite(at: journalFileURL, options: .forMerging) { coordinatedURL in
            try JSONLines.append(Data(try self.lines(of: events).utf8), to: coordinatedURL)
        }

        let existingEvents = try readJournal(journalFileURL)
        guard existingEvents.count > limit else {
            return
        }

        let compactedFileURL = journalDirectory.appending(path: "\(device).\(Int(Date().timeIntervalSince1970 * 1000)).jsonl")
        let compactedLines = try lines(of: compacted(existingEvents))
        try coordinatedWrite(at: compactedFileURL, options: .forReplacing) { coordinatedURL in
            try Data(compactedLines.utf8).write(to: coordinatedURL)
        }
        try coordinatedWrite(at: journalFileURL, options: .forDeleting) { coordinatedURL in
            try FileManager.default.removeItem(at: coordinatedURL)
        }
    }

    private func ownJournal(of device: String, in folder: URL) async -> URL {
        let files = (try? await CloudFolder.files(in: folder, withExtension: "jsonl")) ?? []
        return files.filter { Self.isAppendJournal($0, of: device) }.max { $0.lastPathComponent < $1.lastPathComponent }
            ?? folder.appending(path: "\(device).jsonl")
    }

    private static func isAppendJournal(_ file: URL, of device: String) -> Bool {
        let filename = file.lastPathComponent
        guard file.pathExtension == "jsonl", filename.hasPrefix("\(device).") else {
            return false
        }
        if filename == "\(device).jsonl" {
            return true
        }
        return filename.dropFirst(device.count + 1).dropLast(".jsonl".count).allSatisfy(\.isNumber)
    }

    private static func isJournal(_ file: URL, of device: String) -> Bool {
        file.pathExtension == "jsonl"
            && (file.lastPathComponent == "\(device).jsonl" || file.lastPathComponent.hasPrefix("\(device)."))
    }

    private func lines(of events: [JournalEvent]) throws -> String {
        try events.map { String(decoding: try JSONLines.line($0, encoder: encoder), as: UTF8.self) }.joined()
    }

    private func readJournal(_ file: URL) throws -> [JournalEvent] {
        var rawText = ""
        try coordinatedRead(at: file) { coordinatedURL in
            rawText = (try? String(contentsOf: coordinatedURL, encoding: .utf8)) ?? ""
        }
        return rawText.split(separator: "\n").compactMap { try? decoder.decode(JournalEvent.self, from: Data($0.utf8)) }
    }

    private func coordinatedWrite(at file: URL, options: NSFileCoordinator.WritingOptions, _ write: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: file, options: options, error: &coordinationError) { coordinatedURL in
            do {
                try write(coordinatedURL)
            } catch {
                writeError = error
            }
        }
        if let error = coordinationError ?? writeError {
            throw error
        }
    }

    private func coordinatedRead(at file: URL, _ read: (URL) -> Void) throws {
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(
            readingItemAt: file,
            options: [],
            error: &coordinationError,
            byAccessor: read
        )
        if let coordinationError {
            throw coordinationError
        }
    }

    public func unreadJournalEvents(
        except device: String,
        sync: JournalKnowledge,
        timeout: Duration = .seconds(60)
    ) async throws -> (events: [JournalEvent], applied: [String: Int], waiting: [String]) {
        guard let journalDirectory = journalFolder(),
              let journalFiles = try? await CloudFolder.files(in: journalDirectory, withExtension: "jsonl") else {
            return ([], sync.applied, [])
        }

        let remoteJournalFiles = journalFiles.filter { !Self.isJournal($0, of: device) }
        var appliedCounts = sync.applied.filter { filename, _ in
            remoteJournalFiles.contains { $0.lastPathComponent == filename }
        }
        var unreadEvents: [JournalEvent] = []
        var pendingDownloads: [String] = []

        for journalFileURL in remoteJournalFiles {
            let journalFilename = journalFileURL.lastPathComponent
            do {
                try await CloudFolder.download(journalFileURL, timeout: timeout)
            } catch CloudFolderError.notDownloaded(_, _) {
                pendingDownloads.append(journalFilename)
                continue
            }

            var rawText = ""
            do {
                try coordinatedRead(at: journalFileURL) { coordinatedURL in
                    rawText = (try? String(contentsOf: coordinatedURL, encoding: .utf8)) ?? ""
                }
            } catch {
                pendingDownloads.append(journalFilename)
                continue
            }

            let rawLines = rawText.split(separator: "\n", omittingEmptySubsequences: true)
            let completeLineCount = rawText.hasSuffix("\n") ? rawLines.count : max(rawLines.count - 1, 0)
            var readLineCount = appliedCounts[journalFilename] ?? 0
            for rawLine in rawLines.dropFirst(readLineCount).prefix(max(completeLineCount - readLineCount, 0)) {
                if let event = try? decoder.decode(JournalEvent.self, from: Data(rawLine.utf8)) {
                    unreadEvents.append(event)
                }
                readLineCount += 1
            }
            appliedCounts[journalFilename] = readLineCount
        }
        return (unreadEvents, appliedCounts, pendingDownloads)
    }

    public static func coverFile(root: URL, materialID: String) -> URL {
        root.appending(path: "covers").appending(path: articleDirectory(root: root, materialID: materialID).lastPathComponent)
    }

    private static func placeInCloud(_ item: URL, at destination: URL) throws {
        let stagingFileURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.copyItem(at: item, to: stagingFileURL)
        defer { try? FileManager.default.removeItem(at: stagingFileURL) }

        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        var coordinationError: NSError?
        var coordinationFailure: Error?
        NSFileCoordinator().coordinate(
            writingItemAt: destination,
            options: .forReplacing,
            error: &coordinationError
        ) { coordinatedURL in
            do {
                if FileManager.default.fileExists(atPath: coordinatedURL.path) {
                    _ = try FileManager.default.replaceItemAt(coordinatedURL, withItemAt: stagingFileURL)
                } else {
                    try FileManager.default.moveItem(at: stagingFileURL, to: coordinatedURL)
                }
            } catch {
                coordinationFailure = error
            }
        }
        if let error = coordinationError ?? coordinationFailure {
            throw error
        }
    }

    private func writeThumbnail(of picture: URL, to destination: URL) throws {
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 800,
        ]
        guard let imageSource = CGImageSourceCreateWithURL(picture as CFURL, nil),
              let thumbnailImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnailOptions as CFDictionary) else {
            return
        }

        let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(thumbnailImage.alphaInfo)
        let imageTypeIdentifier = (isOpaque ? UTType.jpeg : UTType.png).identifier as CFString
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        guard let imageDestination = CGImageDestinationCreateWithURL(
            destination as CFURL,
            imageTypeIdentifier,
            1,
            nil
        ) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
        }
        CGImageDestinationAddImage(imageDestination, thumbnailImage, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(imageDestination) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    public func article(_ materialID: String, revision: String?) throws -> ImportPackage {
        guard let articleURL = Self.articleFile(
            root: root,
            materialID: materialID,
            path: Self.textName,
            revision: revision
        ) else {
            throw LibraryError.escapedPath
        }
        return try decoder.decode(ImportPackage.self, from: Data(contentsOf: articleURL))
    }

    private func writeText(_ package: ImportPackage, revision: String?) throws {
        guard let articleURL = Self.articleFile(
            root: root,
            materialID: package.material.id,
            path: Self.textName,
            revision: revision
        ) else {
            throw LibraryError.escapedPath
        }
        try FileManager.default.createDirectory(at: articleURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(package).write(to: articleURL, options: .atomic)
    }

    public static func articleFolder(root: URL, materialID: String, revision: String?) -> URL {
        let materialDirectory = articleDirectory(root: root, materialID: materialID)
        guard let revision, !revision.isEmpty else {
            return materialDirectory
        }
        return materialDirectory.appending(path: revision, directoryHint: .isDirectory)
    }

    public static func articleFile(
        root: URL,
        materialID: String,
        path: String,
        revision: String? = nil
    ) -> URL? {
        guard revision?.contains("/") != true, revision?.contains("..") != true else {
            return nil
        }
        var materialDirectory = articleDirectory(root: root, materialID: materialID)
        if let revision, !revision.isEmpty {
            materialDirectory = materialDirectory.appending(path: revision)
        }
        return contained(path, in: materialDirectory)
    }

    static func contained(_ path: String, in folder: URL) -> URL? {
        PackagePath.resolves(path, in: folder)
    }

    private func absorbLegacyNotes(_ notes: [Note], into snapshot: inout LibrarySnapshot) -> Bool {
        guard !notes.isEmpty else {
            return false
        }
        for legacyNote in notes where !snapshot.annotations.contains(where: { $0.id == legacyNote.id }) {
            let piece: Int
            if let blockID = legacyNote.blockID, let parsedPiece = ReadingPosition(blockID: blockID).pieceIndex {
                piece = parsedPiece
            } else {
                piece = 0
            }
            snapshot.annotations.append(
                Annotation(
                    id: legacyNote.id,
                    materialID: legacyNote.materialID,
                    piece: piece,
                    text: "",
                    note: legacyNote.text
                )
            )
        }
        return true
    }

    private func absorbLegacyArticlePositions(into progress: inout ReadingProgress, packages: [ImportPackage]) -> Bool {
        var didMigrate = false
        for (materialID, position) in progress.positions {
            guard let package = packages.first(where: { $0.material.id == materialID }),
                  let piece = ArticleBody.legacyPiece(for: position, in: package) else {
                continue
            }
            progress.positions[materialID] = .piece(piece)
            didMigrate = true
        }
        return didMigrate
    }

    private func readLegacyPackages() -> [ImportPackage] {
        let packagesDirectory = root.appending(path: "packages")
        guard let packageFiles = try? FileManager.default.contentsOfDirectory(
            at: packagesDirectory,
            includingPropertiesForKeys: nil
        ) else {
            corruptPackageNames = []
            return []
        }
        var loadedPackages: [ImportPackage] = []
        var corruptFilenames: [String] = []
        for packageFileURL in packageFiles.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            do {
                loadedPackages.append(try decoder.decode(ImportPackage.self, from: Data(contentsOf: packageFileURL)))
            } catch {
                corruptFilenames.append(packageFileURL.lastPathComponent)
            }
        }
        corruptPackageNames = corruptFilenames
        return loadedPackages
    }

    private func sweepArticleRevisions(_ snapshot: LibrarySnapshot) throws {
        try sweepCloudCopies(snapshot)

        let articlesDirectory = root.appending(path: "articles")
        guard let materialDirectories = try? FileManager.default.contentsOfDirectory(
            at: articlesDirectory,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else {
            return
        }

        let activeRevisionByDirectory = Dictionary(
            uniqueKeysWithValues: snapshot.articleRevisions.map {
                (Self.articleDirectory(root: root, materialID: $0.key).lastPathComponent, $0.value)
            }
        )
        let localDirectoryNames = Set(
            snapshot.articles
                .filter { $0.delivery == nil }
                .map { Self.articleDirectory(root: root, materialID: $0.material.id).lastPathComponent }
        )

        for materialDirectoryURL in materialDirectories {
            guard localDirectoryNames.contains(materialDirectoryURL.lastPathComponent) else {
                try FileManager.default.removeItem(at: materialDirectoryURL)
                continue
            }
            let activeRevision = activeRevisionByDirectory[materialDirectoryURL.lastPathComponent]
            guard let childURLs = try? FileManager.default.contentsOfDirectory(
                at: materialDirectoryURL,
                includingPropertiesForKeys: nil
            ) else {
                continue
            }
            for childURL in childURLs {
                if let activeRevision {
                    if childURL.lastPathComponent != activeRevision {
                        try FileManager.default.removeItem(at: childURL)
                    }
                } else if UUID(uuidString: childURL.lastPathComponent) != nil {
                    try FileManager.default.removeItem(at: childURL)
                }
            }
        }
    }

    private func sweepCloudCopies(_ snapshot: LibrarySnapshot) throws {
        let cloudEntries = snapshot.articles.filter { $0.delivery != nil }
        let digestByDirectory = Dictionary(
            cloudEntries.map {
                (Self.articleDirectory(root: root, materialID: $0.material.id).lastPathComponent, $0.textDigest)
            },
            uniquingKeysWith: { first, _ in first }
        )

        let unpackedCacheDirectory = cache.appending(path: "articles")
        for materialDirectoryURL in (try? FileManager.default.contentsOfDirectory(
            at: unpackedCacheDirectory,
            includingPropertiesForKeys: nil
        )) ?? [] {
            guard let activeDigest = digestByDirectory[materialDirectoryURL.lastPathComponent] else {
                try FileManager.default.removeItem(at: materialDirectoryURL)
                continue
            }
            for cachedCopyURL in (try? FileManager.default.contentsOfDirectory(
                at: materialDirectoryURL,
                includingPropertiesForKeys: nil
            )) ?? [] where cachedCopyURL.lastPathComponent != activeDigest {
                try FileManager.default.removeItem(at: cachedCopyURL)
            }
        }

        let coveredFilenames = Set(
            cloudEntries
                .filter { entry in
                    if case .stored = entry.cover {
                        return true
                    }
                    return false
                }
                .map { Self.coverFile(root: root, materialID: $0.material.id).lastPathComponent }
        )
        for coverFileURL in (try? FileManager.default.contentsOfDirectory(
            at: root.appending(path: "covers"),
            includingPropertiesForKeys: nil
        )) ?? [] where !coveredFilenames.contains(coverFileURL.lastPathComponent) {
            try FileManager.default.removeItem(at: coverFileURL)
        }
    }

    private static func articleDirectory(root: URL, materialID: String) -> URL {
        let directoryName = Data(materialID.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        return root.appending(path: "articles").appending(path: directoryName)
    }
}

import CryptoKit
@_exported import FolderSync
import Foundation
import MediaPipeline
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
    public static var defaultStorageURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "REED")
    }

    public static var defaultCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "REED")
    }

    public static func fileExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    public static func removeTemporaryFile(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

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

    struct CachedArticleState: Sendable {
        let modified: Date
        let size: Int
        let state: PerArticleState
    }

    struct CachedCollections: Sendable {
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

    struct ScannedArticleStates: Sendable {
        let states: [String: PerArticleState]
        let updatedStates: [URL: CachedArticleState]
        let collections: CollectionsIndex
        let updatedCollections: CachedCollections?
        let waiting: Int
        let packages: [ScannedPackageEntry]
    }

    public nonisolated let root: URL
    public nonisolated let cache: URL
    public private(set) var cloudFolder: URL?
    public private(set) var corruptPackageNames: [String] = []
    var legacyVideoFiles: [String: String] = [:]
    var auditEvents: [URL: (modified: Date, size: Int, events: [JournalEvent])] = [:]
    var cachedArticleStates: [URL: CachedArticleState] = [:]
    var cachedCollections: CachedCollections?
    var stateCacheVersion = 0
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()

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

    func requireCloudFolder() throws -> URL {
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

    var searchFolder: URL {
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

    static let textName = "text.json"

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

    public static func coverFile(root: URL, materialID: String) -> URL {
        root.appending(path: "covers").appending(path: articleDirectory(root: root, materialID: materialID).lastPathComponent)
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

    static func articleDirectory(root: URL, materialID: String) -> URL {
        let directoryName = Data(materialID.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        return root.appending(path: "articles").appending(path: directoryName)
    }
}

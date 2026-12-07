import Foundation

public struct LibrarySnapshot: Codable, Equatable, Sendable {
    public var articles: [ArticleEntry] = []
    public var browserCatalog: BrowserCatalog?
    public var albums: [String] = []
    public var placements: [String: [String]] = [:]
    public var annotations: [Annotation] = []
    public var archived: [String] = []
    public var addedAt: [String: Date] = [:]
    public var articleRevisions: [String: String] = [:]
    public var deletedAt: [String: Date] = [:]
    public var titles: [String: String] = [:]

    public init() {
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        articles = try container.decodeIfPresent([ArticleEntry].self, forKey: .articles) ?? []
        browserCatalog = try container.decodeIfPresent(BrowserCatalog.self, forKey: .browserCatalog)
        albums = try container.decodeIfPresent([String].self, forKey: .albums) ?? []
        placements = try container.decodeIfPresent([String: [String]].self, forKey: .placements) ?? [:]
        annotations = try container.decodeIfPresent([Annotation].self, forKey: .annotations) ?? []
        archived = try container.decodeIfPresent([String].self, forKey: .archived) ?? []
        addedAt = try container.decodeIfPresent([String: Date].self, forKey: .addedAt) ?? [:]
        articleRevisions = try container.decodeIfPresent([String: String].self, forKey: .articleRevisions) ?? [:]
        deletedAt = try container.decodeIfPresent([String: Date].self, forKey: .deletedAt) ?? [:]
        titles = try container.decodeIfPresent([String: String].self, forKey: .titles) ?? [:]
    }

    public func isArchived(_ materialID: String) -> Bool {
        archived.contains(materialID)
    }

    public func albums(of materialID: String) -> [String] {
        placements[materialID] ?? []
    }

    public func materialID(forPage url: URL) -> String? {
        let pageKey = SourceIndex.key(url)
        let matchingArticles = articles.filter { $0.material.sourceURL.map(SourceIndex.key) == pageKey }
        return (matchingArticles.first { $0.material.kind != .link } ?? matchingArticles.first)?.material.id
    }

    public func source(of itemID: String) -> SourceRef? {
        guard let article = articles.first(where: { $0.material.id == itemID }) else {
            return nil
        }
        if let declaredSource = article.material.declaredSource {
            return declaredSource
        }
        guard let sourceURL = article.material.sourceURL else {
            return article.material.authors
        }
        var sourceIndex = SourceIndex(catalog: browserCatalog, declared: articles.compactMap(\.material.source))
        return sourceIndex.source(for: sourceURL)
    }

    public mutating func importPackage(
        _ package: ImportPackage,
        at date: Date,
        delivery: String? = nil,
        deliveredAt: Date? = nil
    ) throws {
        guard package.version == 1 else {
            throw LibraryError.unsupportedVersion(package.version)
        }
        let hasBody = !(package.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasBody || !package.blocks.isEmpty || package.material.kind == .link || package.material.kind == .hub else {
            throw LibraryError.emptyDocument
        }

        let materialID = package.material.id
        if try !replaceLinks(to: package.material) {
            deletedAt[materialID] = deliveredAt ?? date
            return
        }
        deletedAt[materialID] = nil

        let importedEntry = ArticleEntry(package, delivery: delivery, deliveredAt: deliveredAt)
        let finalEntry = titles[materialID].map { importedEntry.renamed(to: $0) } ?? importedEntry
        if let existingIndex = articles.firstIndex(where: { $0.material.id == materialID }) {
            if articles[existingIndex].textDigest != finalEntry.textDigest {
                forgetMarks(of: materialID, before: deliveredAt)
            }
            articles[existingIndex] = finalEntry
        } else {
            articles.append(finalEntry)
            addedAt[materialID] = addedAt[materialID] ?? date
        }

        if placements[materialID] == nil {
            place(materialID, in: package.folders)
        }
    }

    private mutating func replaceLinks(to material: Material) throws -> Bool {
        guard let pageKey = material.sourceURL.map(SourceIndex.key) else {
            return true
        }
        let samePageArticles = articles.filter {
            $0.material.id != material.id && $0.material.sourceURL.map(SourceIndex.key) == pageKey
        }
        if material.kind == .link {
            return !samePageArticles.contains { $0.material.kind != .link }
        }

        for linkEntry in samePageArticles where linkEntry.material.kind == .link {
            let linkID = linkEntry.material.id
            place(material.id, in: albums(of: linkID))
            if placements[material.id] == nil, placements[linkID]?.isEmpty == true {
                placements[material.id] = []
            }
            if isArchived(linkID), !isArchived(material.id) {
                archived.append(material.id)
            }
            if addedAt[material.id] == nil {
                addedAt[material.id] = addedAt[linkID]
            }
            if titles[material.id] == nil, let customTitle = titles[linkID] {
                titles[material.id] = customTitle
            }
            self = try applying(.delete(itemID: linkID))
        }
        return true
    }

    mutating func place(_ materialID: String, in names: [String]) {
        let trimmedNames = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !trimmedNames.isEmpty else {
            return
        }
        placements[materialID] = Self.ordered(albums(of: materialID) + trimmedNames)
        albums = Self.ordered(albums + trimmedNames)
    }

    mutating func retireAlbums(_ names: [String]) {
        albums.removeAll(where: names.contains)
        for (materialID, currentAlbums) in placements {
            let remainingAlbums = currentAlbums.filter { !names.contains($0) }
            placements[materialID] = remainingAlbums.isEmpty && !currentAlbums.isEmpty ? nil : remainingAlbums
        }
    }

    mutating func forgetMarks(of materialID: String, before date: Date? = nil) {
        annotations.removeAll { annotation in
            guard annotation.materialID == materialID else {
                return false
            }
            guard let date, let updatedAt = annotation.updatedAt else {
                return true
            }
            return updatedAt < date
        }
    }

    static func ordered(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }
}

public enum LibraryError: Error, Equatable {
    case unsupportedVersion(Int)
    case emptyDocument
    case escapedPath
    case albumNameTaken(String)
    case emptyAlbumName
    case emptyMaterialTitle
    case cloudFolderMissing
    case catalogSyncing
    case catalogMalformed(String)
}

extension LibraryError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .unsupportedVersion(version): "Unsupported package version \(version)."
        case .emptyDocument: "The document has no text."
        case .escapedPath: "A file path points outside the library."
        case let .albumNameTaken(name): "A collection named “\(name)” already exists."
        case .emptyAlbumName: "Enter a collection name."
        case .emptyMaterialTitle: "Enter a title."
        case .cloudFolderMissing: "This item lives in the REED folder in iCloud Drive. Choose that folder again with + → File."
        case .catalogSyncing: "The folder’s catalog is still syncing from iCloud. Try again in a moment."
        case let .catalogMalformed(detail): "catalog.json could not be read: \(detail)"
        }
    }
}


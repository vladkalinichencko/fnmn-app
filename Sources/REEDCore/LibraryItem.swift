import Foundation

public struct LibraryItem: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case article
        case video
        case book
        case link
        case hub
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let byline: String?
    public let source: SourceRef?
    public let originalURL: URL?
    public let addedAt: Date?
    public let excerpt: String?
    public let cover: Cover?
    public let textDigest: String

    public init(
        id: String,
        kind: Kind,
        title: String,
        byline: String? = nil,
        source: SourceRef?,
        originalURL: URL?,
        addedAt: Date?,
        excerpt: String?,
        cover: Cover?,
        textDigest: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.byline = byline
        self.source = source
        self.originalURL = originalURL
        self.addedAt = addedAt
        self.excerpt = excerpt
        self.cover = cover
        self.textDigest = textDigest
    }
}

public struct SourceRef: Hashable, Identifiable, Sendable {
    public let name: String
    public let homepage: URL?

    public var id: String {
        homepage?.absoluteString ?? name
    }
}

public struct SourceSummary: Identifiable, Hashable, Sendable {
    public let source: SourceRef
    public let count: Int

    public init(source: SourceRef, count: Int) {
        self.source = source
        self.count = count
    }

    public var id: String {
        source.id
    }

    public var name: String {
        source.name
    }
}

public struct StandaloneSource: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let url: URL?
    public let hubItem: LibraryItem?

    public init(
        id: String,
        name: String,
        url: URL?,
        hubItem: LibraryItem? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.hubItem = hubItem
    }
}

extension LibraryItem.Kind {
    init(_ kind: Material.Kind) {
        self = switch kind {
        case .article: .article
        case .video: .video
        case .book: .book
        case .link: .link
        case .hub: .hub
        }
    }
}

extension Material {
    var declaredSource: SourceRef? {
        guard let source, let name = source.name else {
            return nil
        }
        return SourceRef(name: name, homepage: source.homepage)
    }

    var authors: SourceRef? {
        byline.map { SourceRef(name: $0, homepage: nil) }
    }
}

public enum Cover: Codable, Hashable, Sendable {
    case articleFile(materialID: String, path: String)
    case stored(materialID: String)
    case remote(URL)
}

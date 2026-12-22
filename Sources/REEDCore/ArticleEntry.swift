import CryptoKit
import Foundation

public struct ArticleEntry: Codable, Equatable, Sendable {
    public let material: Material
    let originalTitle: String?
    public let excerpt: String?
    public let cover: Cover?
    public let searchText: String
    public let textDigest: String
    public let delivery: String?
    public let deliveredAt: Date?
    public let serverJobID: String?

    public init(_ package: ImportPackage, delivery: String? = nil, deliveredAt: Date? = nil) {
        material = package.material
        serverJobID = package.serverJobID
        originalTitle = nil
        self.deliveredAt = deliveredAt
        excerpt = switch package.material.kind {
        case .video: package.material.byline
        case .link, .hub: package.material.sourceURL?.host()
        case .article, .book: ArticleBody.excerpt(package.body)
        }
        self.delivery = delivery
        cover = switch (package.cover, delivery) {
        case (.articleFile?, _?): .stored(materialID: package.material.id)
        case let (cover, _): cover
        }
        let readingMarkdown = ArticleBody.readingMarkdown(body: package.body, blocks: package.blocks)
        let searchFields = [
            package.material.title,
            package.material.sourceURL?.absoluteString ?? "",
            package.material.byline ?? ""
        ] + package.sections.map(\.title) + ArticleBody.headings(in: readingMarkdown).map(\.title)
        searchText = TextFold.folded(searchFields.joined(separator: "\n"))
        textDigest = Self.digest(package)
    }

    private init(
        material: Material,
        originalTitle: String?,
        excerpt: String?,
        cover: Cover?,
        searchText: String,
        textDigest: String,
        delivery: String?,
        deliveredAt: Date?,
        serverJobID: String?
    ) {
        self.material = material
        self.serverJobID = serverJobID
        self.originalTitle = originalTitle
        self.excerpt = excerpt
        self.cover = cover
        self.searchText = searchText
        self.textDigest = textDigest
        self.delivery = delivery
        self.deliveredAt = deliveredAt
    }

    public func renamed(to title: String) -> ArticleEntry {
        let updatedMaterial = Material(
            id: material.id,
            kind: material.kind,
            title: title,
            sourceURL: material.sourceURL,
            byline: material.byline,
            source: material.source
        )
        let previousFoldedTitle = TextFold.folded(material.title)
        let updatedFoldedTitle = TextFold.folded(title)
        let updatedSearchText: String
        if searchText.hasPrefix(previousFoldedTitle + "\n") {
            updatedSearchText = updatedFoldedTitle + String(searchText.dropFirst(previousFoldedTitle.count))
        } else if searchText == previousFoldedTitle {
            updatedSearchText = updatedFoldedTitle
        } else {
            updatedSearchText = updatedFoldedTitle + "\n" + searchText
        }
        return ArticleEntry(
            material: updatedMaterial,
            originalTitle: title == originalTitle ? nil : originalTitle ?? material.title,
            excerpt: excerpt,
            cover: cover,
            searchText: updatedSearchText,
            textDigest: textDigest,
            delivery: delivery,
            deliveredAt: deliveredAt,
            serverJobID: serverJobID
        )
    }

    private static func digest(_ package: ImportPackage) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var digestHasher = SHA256()
        digestHasher.update(data: Data((package.body ?? "").utf8))
        digestHasher.update(data: (try? encoder.encode(package.blocks)) ?? Data())
        return digestHasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension ArticleEntry {
    public var originalStem: String? {
        delivery.map { ($0 as NSString).deletingPathExtension }
    }

    public func originalName(pathExtension: String) -> String? {
        originalStem.map { pathExtension.isEmpty ? $0 : "\($0).\(pathExtension)" }
    }
}

extension ImportPackage {
    var cover: Cover? {
        if material.kind == .video {
            return material.sourceURL.flatMap(YouTube.videoID(in:))
                .flatMap { URL(string: "https://i.ytimg.com/vi/\($0)/maxresdefault.jpg") }
                .map(Cover.remote)
        }
        guard let body, let imagePath = ArticleBody.firstImagePath(body) else {
            return nil
        }
        return .articleFile(materialID: material.id, path: imagePath)
    }
}

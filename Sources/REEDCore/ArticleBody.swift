import Foundation
import UniformTypeIdentifiers

public enum DocumentBlock: Equatable, Sendable {
    case heading(level: Int, title: String)
    case text(String)
    case image(alt: String, path: String)
    case video(path: String, poster: String? = nil)
    case interactive(url: URL, selector: String?)
}

public struct ArticleHeading: Equatable, Identifiable, Sendable {
    public let level: Int
    public let title: String
    public let piece: Int
    public var id: Int {
        piece
    }
}

public enum ArticleBody {
    public static func blocks(in markdown: String) -> [DocumentBlock] {
        attachingFigures(rawBlocks(in: markdown))
    }

    private static func rawBlocks(in markdown: String) -> [DocumentBlock] {
        MarkdownParts.split(markdown).compactMap { part in
            if let heading = MarkdownParts.heading(part) {
                return .heading(level: heading.level, title: heading.title)
            }
            return block(part)
        }
    }

    private static func attachingFigures(_ blocks: [DocumentBlock]) -> [DocumentBlock] {
        var groupedBlocks: [DocumentBlock] = []
        var pendingFigures: [String] = []
        var hasSeenProse = false

        func flushPendingFigures() {
            guard !pendingFigures.isEmpty else {
                return
            }
            groupedBlocks.append(.text(pendingFigures.joined(separator: "\n\n")))
            pendingFigures = []
        }

        for block in blocks {
            if let figure = figureMarkdown(block) {
                if !hasSeenProse, case .image = block {
                    groupedBlocks.append(block)
                } else if case let .text(previousText)? = groupedBlocks.last, pendingFigures.isEmpty {
                    groupedBlocks[groupedBlocks.count - 1] = .text(previousText + "\n\n" + figure)
                } else {
                    pendingFigures.append(figure)
                }
            } else if case let .text(proseText) = block {
                groupedBlocks.append(.text((pendingFigures + [proseText]).joined(separator: "\n\n")))
                pendingFigures = []
                hasSeenProse = true
            } else {
                flushPendingFigures()
                groupedBlocks.append(block)
            }
        }

        flushPendingFigures()
        return groupedBlocks
    }

    private static func figureMarkdown(_ block: DocumentBlock) -> String? {
        switch block {
        case let .image(alt, path): "![\(alt)](\(path))"
        case let .text(text) where text.hasPrefix("```"): text
        default: nil
        }
    }

    public static func imagePaths(in markdown: String) -> [String] {
        var extractedPaths: [String] = []
        for imageMatch in markdown.matches(of: /!\[[^\]]*\]\(([^)\s]+)\)/) {
            extractedPaths.append(String(imageMatch.1))
        }
        for block in blocks(in: markdown) {
            if case let .video(_, poster?) = block {
                extractedPaths.append(poster)
            }
        }
        return extractedPaths
    }

    public static func headings(in markdown: String) -> [ArticleHeading] {
        blocks(in: markdown).enumerated().compactMap { index, block in
            guard case let .heading(level, title) = block else {
                return nil
            }
            return ArticleHeading(level: level, title: title, piece: index)
        }
    }

    public static func readingMarkdown(body: String?, blocks: [Block]) -> String {
        if let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return body
        }
        return blocks.compactMap { block in
            let plainText = plain(block.html)
            switch block.kind {
            case .heading:
                return plainText.isEmpty ? nil : "## \(plainText)"
            case .image:
                guard let mediaURL = block.mediaURL else {
                    return plainText.isEmpty ? nil : plainText
                }
                return "![\(plainText)](\(mediaURL.absoluteString))"
            default:
                return plainText.isEmpty ? nil : plainText
            }
        }.joined(separator: "\n\n")
    }

    public static func legacyPiece(for position: ReadingPosition, in package: ImportPackage) -> Int? {
        guard position.pieceIndex == nil, package.material.kind == .article else {
            return nil
        }
        guard let block = package.blocks.first(where: { $0.id == position.blockID }),
              let sectionIndex = package.sections.firstIndex(where: { $0.id == block.sectionID }) else {
            return nil
        }

        let headings = headings(in: readingMarkdown(body: package.body, blocks: package.blocks))
        guard headings.indices.contains(sectionIndex) else {
            return nil
        }
        return headings[sectionIndex].piece
    }

    public static func excerpt(_ body: String?, limit: Int? = nil) -> String? {
        guard let body else {
            return nil
        }
        var collected: [String] = []
        var totalLength = 0
        for block in body.prefix(6_000).components(separatedBy: "\n\n") {
            let trimmedBlock = block.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let firstCharacter = trimmedBlock.first, !"#!`$|<>".contains(firstCharacter) else {
                continue
            }
            let isBareURL = !trimmedBlock.contains(where: \.isWhitespace)
                && (trimmedBlock.hasPrefix("http://") || trimmedBlock.hasPrefix("https://"))
            let isStandaloneLink = trimmedBlock.wholeMatch(of: /\[[^\]]+\]\([^)]+\)/) != nil
            if isBareURL || isStandaloneLink {
                continue
            }
            let prosePrefix = trimmedBlock.components(separatedBy: "$").first ?? trimmedBlock
            let plainText = prosePrefix
                .replacing(/!\[([^\]]*)\]\([^)]*\)/) { $0.1 }
                .replacing(/\[([^\]]*)\]\([^)]*\)/) { $0.1 }
                .replacing(/[*_`$]/, with: "")
                .replacing(/\s+/, with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard plainText.contains(where: { $0.isLetter || $0.isNumber }) else {
                continue
            }
            let minimumLength = collected.isEmpty ? 20 : 1
            guard plainText.count >= minimumLength else {
                continue
            }
            if !collected.isEmpty {
                totalLength += 1
            }
            collected.append(plainText)
            totalLength += plainText.count
            if let limit, totalLength >= limit {
                break
            }
        }
        guard !collected.isEmpty else {
            return nil
        }
        let joined = collected.joined(separator: " ")
        if let limit {
            return String(joined.prefix(limit))
        }
        return joined
    }

    public static func firstImagePath(_ body: String) -> String? {
        let markdownPrefix = String(body.prefix(40_000))
        for imageMatch in markdownPrefix.matches(of: /!\[[^\]]*\]\(([^)\s]+)\)/) {
            let imagePath = String(imageMatch.1)
            if isLocalImagePath(imagePath) {
                return imagePath
            }
        }
        for block in blocks(in: markdownPrefix) {
            if case let .video(_, poster?) = block, isLocalImagePath(poster) {
                return poster
            }
        }
        return nil
    }

    public static func isPlayableVideoURL(_ url: URL) -> Bool {
        let pathExtension = url.pathExtension.lowercased()
        return ["m3u8", "mp4", "mov", "m4v"].contains(pathExtension)
    }

    private static func isLocalImagePath(_ path: String) -> Bool {
        let pathExtension = (path as NSString).pathExtension.lowercased()
        return PackagePath.isSafe(path)
            && URL(string: path)?.scheme == nil
            && UTType(filenameExtension: pathExtension)?.conforms(to: .image) == true
    }

    private static func block(_ text: String) -> DocumentBlock {
        if text.hasPrefix("```") {
            let openingFenceLine = text
                .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                .first
                .map(String.init) ?? ""
            let fenceLanguage = openingFenceLine.trimmingCharacters(in: .whitespaces).dropFirst(3)
            let fenceLines = text
                .split(separator: "\n")
                .dropFirst()
                .dropLast()
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            if fenceLanguage == "reed-interactive",
               let interactiveAddress = fenceLines.first,
               let interactiveURL = URL(string: interactiveAddress),
               interactiveURL.scheme == "http"
                || interactiveURL.scheme == "https"
                || (interactiveURL.scheme == nil && interactiveURL.pathExtension == "html") {
                return .interactive(url: interactiveURL, selector: fenceLines.dropFirst().first)
            }
            if fenceLanguage == "reed-video", let videoPath = fenceLines.first {
                return .video(path: videoPath, poster: fenceLines.dropFirst().first)
            }
            return .text(text)
        }

        if let imageMatch = text.wholeMatch(of: /!\[([^\]]*)\]\(([^)\s]+)\)/) {
            return .image(alt: String(imageMatch.1), path: String(imageMatch.2))
        }
        if let videoMatch = text.wholeMatch(of: /\[video\]\(([^)\s]+)\)/),
           let videoURL = URL(string: String(videoMatch.1)),
           videoURL.scheme == "http" || videoURL.scheme == "https",
           isPlayableVideoURL(videoURL) {
            return .video(path: videoURL.absoluteString, poster: nil)
        }
        return .text(text)
    }

    private static func plain(_ html: String) -> String {
        html.replacing(/<[^>]+>/, with: " ")
            .replacing(/\s+/, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

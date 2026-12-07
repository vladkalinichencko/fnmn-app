import Foundation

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
    public var id: Int { piece }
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
        var result: [DocumentBlock] = []
        var waiting: [String] = []
        var seenProse = false

        func flushWaiting() {
            guard !waiting.isEmpty else { return }
            result.append(.text(waiting.joined(separator: "\n\n")))
            waiting = []
        }

        for block in blocks {
            if let figure = figureMarkdown(block) {
                if !seenProse, case .image = block {
                    result.append(block)
                } else if case let .text(previous)? = result.last, waiting.isEmpty {
                    result[result.count - 1] = .text(previous + "\n\n" + figure)
                } else {
                    waiting.append(figure)
                }
            } else if case let .text(prose) = block {
                result.append(.text((waiting + [prose]).joined(separator: "\n\n")))
                waiting = []
                seenProse = true
            } else {
                flushWaiting()
                result.append(block)
            }
        }
        flushWaiting()
        return result
    }

    private static func figureMarkdown(_ block: DocumentBlock) -> String? {
        switch block {
        case let .image(alt, path): "![\(alt)](\(path))"
        case let .text(text) where text.hasPrefix("```"): text
        default: nil
        }
    }

    public static func imagePaths(in markdown: String) -> [String] {
        var paths: [String] = []
        for match in markdown.matches(of: /!\[[^\]]*\]\(([^)\s]+)\)/) {
            paths.append(String(match.1))
        }
        for block in blocks(in: markdown) {
            if case let .video(_, poster?) = block {
                paths.append(poster)
            }
        }
        return paths
    }

    public static func headings(in markdown: String) -> [ArticleHeading] {
        blocks(in: markdown).enumerated().compactMap { index, block in
            guard case let .heading(level, title) = block else { return nil }
            return ArticleHeading(level: level, title: title, piece: index)
        }
    }

    public static func readingMarkdown(body: String?, blocks: [Block]) -> String {
        if let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return body
        }
        return blocks.compactMap { block in
            let text = plain(block.html)
            switch block.kind {
            case .heading:
                return text.isEmpty ? nil : "## \(text)"
            case .image:
                guard let url = block.mediaURL else { return text.isEmpty ? nil : text }
                return "![\(text)](\(url.absoluteString))"
            default:
                return text.isEmpty ? nil : text
            }
        }.joined(separator: "\n\n")
    }

    public static func legacyPiece(for position: ReadingPosition, in package: ImportPackage) -> Int? {
        guard position.pieceIndex == nil, package.material.kind == .article else { return nil }
        guard let block = package.blocks.first(where: { $0.id == position.blockID }),
              let index = package.sections.firstIndex(where: { $0.id == block.sectionID }) else { return nil }
        let headings = headings(in: readingMarkdown(body: package.body, blocks: package.blocks))
        guard headings.indices.contains(index) else { return nil }
        return headings[index].piece
    }

    public static func excerpt(_ body: String?, limit: Int = 220) -> String? {
        guard let body else { return nil }
        for block in body.prefix(20_000).components(separatedBy: "\n\n") {
            let text = block.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = text.first, !"#!`$|<>".contains(first) else { continue }
            let prose = text.components(separatedBy: "$").first ?? text
            let plain = prose
                .replacing(/!\[([^\]]*)\]\([^)]*\)/) { $0.1 }
                .replacing(/\[([^\]]*)\]\([^)]*\)/) { $0.1 }
                .replacing(/[*_`$]/, with: "")
                .replacing(/\s+/, with: " ")
            guard plain.count > 40 else { continue }
            return String(plain.prefix(limit))
        }
        return nil
    }

    public static func firstImagePath(_ body: String) -> String? {
        let prefix = String(body.prefix(40_000))
        for match in prefix.matches(of: /!\[[^\]]*\]\(([^)\s]+)\)/) {
            let path = String(match.1)
            if isLocalImagePath(path) {
                return path
            }
        }
        for block in blocks(in: prefix) {
            if case let .video(_, poster?) = block, isLocalImagePath(poster) {
                return poster
            }
        }
        return nil
    }

    public static func isPlayableVideoURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ["m3u8", "mp4", "mov", "m4v"].contains(ext)
    }

    private static func isLocalImagePath(_ path: String) -> Bool {
        let kind = (path as NSString).pathExtension.lowercased()
        return !path.hasPrefix("http") && ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains(kind)
    }

    private static func block(_ text: String) -> DocumentBlock {
        if text.hasPrefix("```") {
            let first = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let kind = first.trimmingCharacters(in: .whitespaces).dropFirst(3)
            let body = text.split(separator: "\n").dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if kind == "reed-interactive", let address = body.first, let url = URL(string: address),
               url.scheme == "http" || url.scheme == "https" || (url.scheme == nil && url.pathExtension == "html") {
                return .interactive(url: url, selector: body.dropFirst().first)
            }
            if kind == "reed-video", let path = body.first {
                return .video(path: path, poster: body.dropFirst().first)
            }
            return .text(text)
        }
        if let match = text.wholeMatch(of: /!\[([^\]]*)\]\(([^)\s]+)\)/) {
            return .image(alt: String(match.1), path: String(match.2))
        }
        if let match = text.wholeMatch(of: /\[video\]\(([^)\s]+)\)/),
           let url = URL(string: String(match.1)),
           url.scheme == "http" || url.scheme == "https",
           isPlayableVideoURL(url) {
            return .video(path: url.absoluteString, poster: nil)
        }
        return .text(text)
    }

    private static func plain(_ html: String) -> String {
        html.replacing(/<[^>]+>/, with: " ")
            .replacing(/\s+/, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

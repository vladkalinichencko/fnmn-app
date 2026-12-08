import Foundation

public struct SearchParagraph: Codable, Equatable, Sendable {
    public let piece: Int
    public let markdown: String

    public init(piece: Int, markdown: String) {
        self.piece = piece
        self.markdown = markdown
    }
}

public struct SearchCue: Codable, Equatable, Sendable {
    public let seconds: Double
    public let text: String

    public init(seconds: Double, text: String) {
        self.seconds = seconds
        self.text = text
    }
}

public struct SearchBody: Codable, Equatable, Sendable {
    public let materialID: String
    public let paragraphs: [SearchParagraph]
    public let cues: [SearchCue]

    init(materialID: String, paragraphs: [SearchParagraph], cues: [SearchCue]) {
        self.materialID = materialID
        self.paragraphs = paragraphs
        self.cues = cues
    }

    public init(_ package: ImportPackage) {
        materialID = package.material.id
        let readingMarkdown = package.material.kind == .video
            ? ""
            : ArticleBody.readingMarkdown(body: package.body, blocks: package.blocks)
        paragraphs = ArticleBody.blocks(in: readingMarkdown).enumerated().compactMap { index, block in
            guard case let .text(paragraphText) = block else {
                return nil
            }
            return SearchParagraph(piece: index, markdown: paragraphText)
        }
        cues = package.blocks.compactMap { block in
            guard block.kind == .transcript, let startSeconds = block.startSeconds else {
                return nil
            }
            let cueText = block.html.trimmingCharacters(in: .whitespacesAndNewlines)
            return cueText.isEmpty ? nil : SearchCue(seconds: startSeconds, text: cueText)
        }
    }
}

public enum SearchSource: String, CaseIterable, Codable, Sendable {
    case material, text, annotation, transcript

    public var title: String {
        switch self {
        case .material: "Titles"
        case .text: "In the Text"
        case .annotation: "Notes and Highlights"
        case .transcript: "Transcripts"
        }
    }
}

public struct SearchExcerpt: Equatable, Sendable {
    public let text: String
    public let span: TextSpan

    public init(text: String, span: TextSpan) {
        self.text = text
        self.span = span
    }
}

extension SearchExcerpt {
    public static func around(_ text: String, span: TextSpan, limit: Int = 180) -> SearchExcerpt {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let leadingTrimCount = Self.leadingWhitespaceUTF16Count(in: text)
        let trimmedParagraph = trimmedText as NSString
        let adjustedStart = max(span.start - leadingTrimCount, 0)
        let adjustedLength = max(span.length, 0)
        let clampedRange = NSIntersectionRange(
            NSRange(location: adjustedStart, length: adjustedLength),
            NSRange(location: 0, length: trimmedParagraph.length)
        )
        guard trimmedParagraph.length > limit else {
            let safeLocation = clampedRange.length > 0 ? clampedRange.location : 0
            return SearchExcerpt(
                text: trimmedText,
                span: TextSpan(start: safeLocation, length: clampedRange.length)
            )
        }

        var windowStart = max(clampedRange.location - 50, 0)
        if windowStart > 0 {
            let leadingSpace = trimmedParagraph.range(
                of: " ",
                options: .backwards,
                range: NSRange(location: 0, length: windowStart)
            )
            windowStart = leadingSpace.location == NSNotFound ? 0 : leadingSpace.location + 1
        }

        var windowEnd = min(windowStart + limit, trimmedParagraph.length)
        if windowEnd < trimmedParagraph.length {
            let trailingSpace = trimmedParagraph.range(
                of: " ",
                options: .backwards,
                range: NSRange(location: windowStart, length: windowEnd - windowStart)
            )
            let candidateEnd = trailingSpace.location == NSNotFound
                ? trimmedParagraph.rangeOfComposedCharacterSequence(at: windowEnd).location
                : trailingSpace.location
            if candidateEnd > clampedRange.location {
                windowEnd = candidateEnd
            }
        }

        let leadingEllipsis = windowStart > 0 ? "…" : ""
        let trailingEllipsis = windowEnd < trimmedParagraph.length ? "…" : ""
        let windowRange = NSRange(location: windowStart, length: max(windowEnd - windowStart, 0))
        let clippedRange = NSIntersectionRange(clampedRange, windowRange)
        let shiftedSpan = clippedRange.length > 0
            ? TextSpan(
                start: clippedRange.location - windowStart + leadingEllipsis.utf16.count,
                length: clippedRange.length
            )
            : TextSpan(start: 0, length: 0)
        return SearchExcerpt(
            text: leadingEllipsis + trimmedParagraph.substring(with: windowRange) + trailingEllipsis,
            span: shiftedSpan
        )
    }

    private static func leadingWhitespaceUTF16Count(in text: String) -> Int {
        var count = 0
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                count += scalar.utf16.count
            } else {
                break
            }
        }
        return count
    }
}

public struct SearchHit: Equatable, Sendable {
    public let itemID: String
    public let source: SearchSource
    public let piece: Int?
    public let seconds: Double?
    public let text: String
    public let span: TextSpan?

    public init(
        itemID: String,
        source: SearchSource,
        piece: Int? = nil,
        seconds: Double? = nil,
        text: String,
        span: TextSpan? = nil
    ) {
        self.itemID = itemID
        self.source = source
        self.piece = piece
        self.seconds = seconds
        self.text = text
        self.span = span
    }

    public static func groupedBySource(_ hits: [SearchHit]) -> [(title: String, hits: [SearchHit])] {
        let hitsBySource = Dictionary(grouping: hits, by: \.source)
        return SearchSource.allCases.compactMap { source in
            let sourceHits = hitsBySource[source] ?? []
            return sourceHits.isEmpty ? nil : (source.title, sourceHits)
        }
    }
}

extension SearchHit: Identifiable {
    public var id: String {
        let pieceLabel = piece.map(String.init) ?? "-"
        let timeLabel = seconds.map { String(format: "%.2f", $0) } ?? "-"
        return "\(source.rawValue)#\(itemID)#\(pieceLabel)#\(timeLabel)#\(span?.start ?? -1)#\(span?.length ?? 0)"
    }
}

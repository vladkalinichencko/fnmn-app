import Foundation

public struct ReaderDocument: Equatable, Sendable {
    public let blocks: [DocumentBlock]
    public let repeatedTitle: Int?
    public let lead: Int?
    public let sections: [Int: HeadingSection]
    public let headings: [ArticleHeading]
    public let plates: [Int]

    public init(markdown: String, title: String) {
        let parsedBlocks = ArticleBody.blocks(in: markdown)
        self.blocks = parsedBlocks

        let repeatedTitleIndex = parsedBlocks.firstIndex { block in
            if case let .heading(_, headingTitle) = block {
                return headingTitle == title
            }
            return false
        }
        self.repeatedTitle = repeatedTitleIndex

        let firstNonHeadingIndex = parsedBlocks.firstIndex { block in
            !Self.isHeading(block)
        }
        let leadImageIndex = firstNonHeadingIndex.flatMap { index -> Int? in
            if case .image = parsedBlocks[index] {
                return index
            }
            return nil
        }
        self.lead = leadImageIndex

        sections = Self.sections(parsedBlocks)
        headings = parsedBlocks.enumerated().compactMap { index, block in
            guard index != repeatedTitleIndex, case let .heading(level, headingTitle) = block else {
                return nil
            }
            return ArticleHeading(level: level, title: headingTitle, piece: index)
        }
        plates = parsedBlocks.indices.filter { index in
            !Self.isHeading(parsedBlocks[index]) && index != leadImageIndex
        }
    }

    public var collapsibleHeadings: Set<Int> {
        Set(
            sections.keys.filter { headingIndex in
                headingIndex != repeatedTitle && holdsBlocks(headingIndex)
            }
        )
    }

    public func heading(before index: Int) -> (index: Int, title: String)? {
        let searchUpperBound = min(max(index, 0), blocks.count)
        for candidateIndex in blocks.indices.prefix(searchUpperBound).reversed() {
            if case let .heading(_, title) = blocks[candidateIndex] {
                return (candidateIndex, title)
            }
        }
        return nil
    }

    private static func isHeading(_ block: DocumentBlock) -> Bool {
        if case .heading = block {
            return true
        }
        return false
    }

    private static func sections(_ blocks: [DocumentBlock]) -> [Int: HeadingSection] {
        var sectionsByHeadingIndex: [Int: HeadingSection] = [:]
        for (headingIndex, block) in blocks.enumerated() {
            guard case let .heading(level, _) = block else {
                continue
            }
            let trailingBlocks = blocks[(headingIndex + 1)...]
            let sectionEndIndex = trailingBlocks.firstIndex { candidate in
                if case let .heading(otherLevel, _) = candidate {
                    return otherLevel <= level
                }
                return false
            } ?? blocks.endIndex
            let plateCount = blocks[(headingIndex + 1)..<sectionEndIndex].filter { !isHeading($0) }.count
            sectionsByHeadingIndex[headingIndex] = HeadingSection(size: plateCount, end: sectionEndIndex)
        }
        return sectionsByHeadingIndex
    }
}

public struct HeadingSection: Equatable, Sendable {
    public let size: Int
    public let end: Int
}

import Foundation

extension ReaderDocument {
    public func visibleBlocks(folded: Set<Int>) -> [Int] {
        var visibleIndices: [Int] = []
        var blockIndex = 0
        while blockIndex < blocks.count {
            defer { blockIndex += 1 }
            if blockIndex == repeatedTitle || blockIndex == lead {
                continue
            }
            visibleIndices.append(blockIndex)
            if folded.contains(blockIndex), let section = sections[blockIndex] {
                blockIndex = section.end - 1
            }
        }
        return visibleIndices
    }

    public var lowestHeadings: Set<Int> {
        Set(sections.filter { index, section in
            index != repeatedTitle && section.size > 0
                && !sections.contains { $0.key > index && $0.key < section.end && $0.value.size > 0 }
        }.keys)
    }

    public func headings(holding block: Int) -> Set<Int> {
        Set(sections.filter { $0.key < block && $0.value.end > block }.keys)
    }

    public func headings(endingAbove block: Int) -> Set<Int> {
        Set(sections.filter { $0.key != repeatedTitle && $0.value.end <= block }.keys)
    }

    public func holdsBlocks(_ heading: Int) -> Bool {
        (sections[heading]?.end ?? 0) > heading + 1
    }
}

public func readingPlaceTarget(place: Int?, visible: [Int]) -> Int? {
    guard let place else {
        return visible.first
    }
    if visible.contains(place) {
        return place
    }
    return visible.last(where: { $0 <= place }) ?? visible.first
}

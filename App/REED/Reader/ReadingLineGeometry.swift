import CoreGraphics
import Foundation
import REEDCore
import REEDDesignSystem

struct ReadingLineGeometry {
    struct LineStop {
        let line: ReadingLine
        let range: ClosedRange<Double>
    }

    private struct BlockStops {
        let piece: Int
        let row: CGRect
        let top: Double
        let inside: [ClosedRange<Double>]
        let hasMeasuredLines: Bool
    }

    let document: ReaderDocument
    private(set) var rows: [Int: CGRect] = [:]
    private(set) var shown: Set<Int> = []
    private var textLines: [ClosedRange<Double>] = []
    private var textLinesByPiece: [Int: [ClosedRange<Double>]] = [:]
    private var stopsByPiece: [Int: BlockStops] = [:]

    init(document: ReaderDocument) {
        self.document = document
    }

    func normalizedLine(_ line: ReadingLine, visible: [Int]) -> ReadingLine {
        guard visible.contains(line.piece),
              let blockStops = stops(of: line.piece) else {
            return line
        }
        if line.fraction <= 0 {
            return ReadingLine(piece: line.piece, fraction: 0)
        }
        if line.fraction >= 1 {
            return ReadingLine(piece: line.piece, fraction: 1)
        }
        let contentHeight = max(Double(blockStops.row.height - REEDSpacing.gap), 1)
        let verticalPosition = Double(blockStops.row.minY) + line.fraction * contentHeight
        var candidateStops = blockStops.inside.map { stopRange in
            let candidateY = min(max(verticalPosition, stopRange.lowerBound), stopRange.upperBound)
            return candidateY
        }
        if blockStops.hasMeasuredLines {
            candidateStops.append(blockStops.top)
        }
        guard let snappedY = candidateStops.min(by: { abs($0 - verticalPosition) < abs($1 - verticalPosition) }) else {
            if blockStops.hasMeasuredLines {
                return ReadingLine(piece: line.piece, fraction: line.fraction < 0.5 ? 0 : 1)
            }
            return line
        }
        if blockStops.hasMeasuredLines && snappedY == blockStops.top {
            return ReadingLine(piece: line.piece, fraction: 0)
        }
        let bottomEdge = Double(blockStops.row.maxY - REEDSpacing.gap / 2)
        if line.piece == visible.last && snappedY == bottomEdge {
            return ReadingLine(piece: line.piece, fraction: 1)
        }
        let snappedFraction = min(max((snappedY - Double(blockStops.row.minY)) / contentHeight, 0), 1)
        return ReadingLine(piece: line.piece, fraction: snappedFraction)
    }

    func y(of line: ReadingLine, visible: [Int]) -> CGFloat? {
        guard visible.contains(line.piece) else {
            return visible
                .last { $0 < line.piece }
                .flatMap { shown.contains($0) ? rows[$0] : nil }
                .map { $0.maxY - REEDSpacing.gap / 2 }
        }

        guard let blockStops = stops(of: line.piece) else {
            return nil
        }
        let resolvedLine = normalizedLine(line, visible: visible)
        guard resolvedLine.fraction > 0 else {
            return CGFloat(blockStops.top)
        }
        guard resolvedLine.fraction < 1 else {
            return blockStops.row.maxY - REEDSpacing.gap / 2
        }

        let contentHeight = max(Double(blockStops.row.height - REEDSpacing.gap), 1)
        let verticalPosition = Double(blockStops.row.minY) + resolvedLine.fraction * contentHeight
        return CGFloat(ReadingLine.nearest(to: verticalPosition, in: blockStops.inside) ?? verticalPosition)
    }

    func line(near y: CGFloat, visible: [Int]) -> ReadingLine? {
        let targetY = Double(y)
        var closestLine: (line: ReadingLine, distance: Double)?

        for blockStops in visible.compactMap(stops(of:)) {
            let contentHeight = max(Double(blockStops.row.height - REEDSpacing.gap), 1)
            let lineCandidates = blockStops.inside.map { stopRange in
                let candidateY = min(max(targetY, stopRange.lowerBound), stopRange.upperBound)
                let fraction = min(max((candidateY - Double(blockStops.row.minY)) / contentHeight, 0), 1)
                return (candidateY, fraction)
            }

            for (candidateY, fraction) in [(blockStops.top, 0)] + lineCandidates
                where abs(candidateY - targetY) < closestLine?.distance ?? .infinity {
                closestLine = (ReadingLine(piece: blockStops.piece, fraction: fraction), abs(candidateY - targetY))
            }
        }

        return closestLine?.line
    }

    func lineStops(visible: [Int]) -> [LineStop] {
        var result: [LineStop] = []
        let lastVisiblePiece = visible.last

        for blockStops in visible.compactMap(stops(of:)) {
            let contentHeight = max(Double(blockStops.row.height - REEDSpacing.gap), 1)
            let bottomEdge = Double(blockStops.row.maxY - REEDSpacing.gap / 2)
            result.append(
                LineStop(
                    line: ReadingLine(piece: blockStops.piece, fraction: 0),
                    range: blockStops.top ... blockStops.top
                )
            )
            for stopRange in blockStops.inside {
                let isDocumentEnd = blockStops.piece == lastVisiblePiece
                    && stopRange.lowerBound == bottomEdge
                    && stopRange.upperBound == bottomEdge
                let fraction = isDocumentEnd
                    ? 1
                    : min(max((stopRange.lowerBound - Double(blockStops.row.minY)) / contentHeight, 0), 1)
                result.append(
                    LineStop(
                        line: ReadingLine(piece: blockStops.piece, fraction: fraction),
                        range: stopRange
                    )
                )
            }
        }

        return result
    }

    func stopIndex(of line: ReadingLine, in allStops: [LineStop], visible: [Int]) -> Int? {
        guard let lineY = y(of: line, visible: visible).map(Double.init) else {
            return nil
        }
        let stopDistance = { (stopRange: ClosedRange<Double>) in
            abs(min(max(lineY, stopRange.lowerBound), stopRange.upperBound) - lineY)
        }
        return allStops.indices.min {
            stopDistance(allStops[$0].range) < stopDistance(allStops[$1].range)
        }
    }

    func stop(of line: ReadingLine, visible: [Int]) -> Int? {
        stopIndex(of: line, in: lineStops(visible: visible), visible: visible)
    }

    func nextLine(after currentLine: ReadingLine, visible: [Int]) -> ReadingLine? {
        let allStops = lineStops(visible: visible)
        if let currentIndex = stopIndex(of: currentLine, in: allStops, visible: visible) {
            if currentIndex + 1 < allStops.count {
                return allStops[currentIndex + 1].line
            }
            if let lastStopPiece = allStops.last?.line.piece,
               let nextVisiblePiece = visible.first(where: { $0 > lastStopPiece }) {
                return ReadingLine(piece: nextVisiblePiece, fraction: 0)
            }
            return nil
        }
        if let nextVisiblePiece = visible.first(where: { $0 > currentLine.piece }) {
            return ReadingLine(piece: nextVisiblePiece, fraction: 0)
        }
        return nil
    }

    mutating func rebuildAllStops(visible: [Int]) {
        textLinesByPiece.removeAll(keepingCapacity: true)
        stopsByPiece.removeAll(keepingCapacity: true)
        for piece in rows.keys {
            rebuildStop(for: piece, lastVisiblePiece: visible.last)
        }
    }

    mutating func rowChanged(_ index: Int, _ row: CGRect, visible: [Int]) -> Bool {
        guard rows[index] != row else {
            return false
        }
        rows[index] = row
        rebuildStop(for: index, lastVisiblePiece: visible.last)
        return true
    }

    mutating func shownChanged(_ blocks: [Int], visible: [Int]) -> Bool {
        let updatedShown = Set(blocks)
        guard updatedShown != shown else {
            return false
        }
        shown = updatedShown
        for piece in updatedShown where rows[piece] != nil && stopsByPiece[piece] == nil {
            rebuildStop(for: piece, lastVisiblePiece: visible.last)
        }
        return true
    }

    mutating func textLinesChanged(_ lines: [ClosedRange<CGFloat>], visible: [Int]) -> Bool {
        let merged = ReadingLine.merged(lines.map { Double($0.lowerBound)...Double($0.upperBound) })
        guard merged != textLines else {
            return false
        }
        textLines = merged
        rebuildAllStops(visible: visible)
        return true
    }

    private func stops(of piece: Int) -> BlockStops? {
        guard shown.contains(piece) else {
            return nil
        }
        return stopsByPiece[piece]
    }

    private func textLines(in contentRange: ClosedRange<Double>) -> [ClosedRange<Double>] {
        guard !textLines.isEmpty else {
            return []
        }

        var lower = 0
        var upper = textLines.count
        while lower < upper {
            let midpoint = lower + (upper - lower) / 2
            if textLines[midpoint].lowerBound < contentRange.lowerBound {
                lower = midpoint + 1
            } else {
                upper = midpoint
            }
        }

        var startIndex = lower
        while startIndex > 0, textLines[startIndex - 1].upperBound + 1 >= contentRange.lowerBound {
            startIndex -= 1
        }

        var bucketedLines: [ClosedRange<Double>] = []
        var scanIndex = startIndex
        while scanIndex < textLines.count, textLines[scanIndex].lowerBound <= contentRange.upperBound {
            let lineRange = textLines[scanIndex]
            let lineMidpoint = (lineRange.lowerBound + lineRange.upperBound) / 2
            if contentRange.contains(lineMidpoint) {
                bucketedLines.append(lineRange)
            }
            scanIndex += 1
        }
        return bucketedLines
    }

    private mutating func rebuildStop(for piece: Int, lastVisiblePiece: Int?) {
        guard let rowFrame = rows[piece], document.blocks.indices.contains(piece) else {
            textLinesByPiece[piece] = nil
            stopsByPiece[piece] = nil
            return
        }

        let contentRange = Double(rowFrame.minY)...Double(rowFrame.maxY - REEDSpacing.gap)
        let matchingTextLines = textLines(in: contentRange)
        textLinesByPiece[piece] = matchingTextLines

        let isTextBlock = switch document.blocks[piece] {
        case .heading, .text: true
        case .image, .video, .interactive: false
        }

        let firstLineTop = if case .heading = document.blocks[piece], let firstLine = matchingTextLines.first {
            firstLine.lowerBound
        } else {
            contentRange.lowerBound
        }

        let insideStops = isTextBlock && matchingTextLines.isEmpty
            ? []
            : ReadingLine.stops(within: contentRange, lines: matchingTextLines)
        let bottomEdge = Double(rowFrame.maxY - REEDSpacing.gap / 2)

        stopsByPiece[piece] = BlockStops(
            piece: piece,
            row: rowFrame,
            top: (contentRange.lowerBound - Double(REEDSpacing.gap) + firstLineTop) / 2,
            inside: piece == lastVisiblePiece ? insideStops + [bottomEdge...bottomEdge] : insideStops,
            hasMeasuredLines: !isTextBlock || !matchingTextLines.isEmpty
        )
    }
}

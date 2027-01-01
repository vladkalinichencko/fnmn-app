import Foundation
import REEDCore

enum Column: Equatable {
    case laidOut
    case jumping(to: Int, hiding: Bool)
}

enum FindResult: Equatable {
    case idle
    case searching
    case matches([TextMatch], current: Int)
}

struct FindState: Equatable {
    var query = ""
    var result = FindResult.idle

    var matches: [TextMatch] {
        if case let .matches(matches, _) = result {
            return matches
        }
        return []
    }

    var current: Int? {
        if case let .matches(matches, current) = result, matches.indices.contains(current) {
            return current
        }
        return nil
    }
}

struct ReaderState: Equatable {
    var mode = PlateMode.reading
    var folded: Set<Int> = []
    var place: Int?
    var furthestPlace: Int?
    var scrollID: Int?
    var column = Column.laidOut
    var keepsPlace = false
    var opening: Int? {
        if case let .jumping(to, _) = column {
            return to
        }
        return nil
    }

    var hidesColumn: Bool {
        if case .jumping(_, hiding: true) = column {
            return true
        }
        return false
    }
    var showsLine = false
    var line: ReadingLine?
    var speedStart: ReadingLine?
    var find: FindState?
}

enum ReturnDirection: Equatable {
    case up
    case down
}

struct ReturnTarget: Equatable {
    let piece: Int
    let direction: ReturnDirection
}

enum ReaderAction {
    case opened
    case scrolled(Int)
    case plate(PlateAction)
    case toggleSection(Int)
    case jumpToHeading(Int)
    case foldAll(Bool)
    case mark(AnnotationCommand, AnnotationTarget)
    case readThrough(Int?)
    case showLine(Bool)
    case moveLine(ReadingLine)
    case settleLine
    case advanceLine
    case ask(String, piece: Int)
    case copyPrompt(String, piece: Int)
    case speedReading(Bool)
    case speedRead(ReadingLine)
    case narratedPiece(Int)
    case narratedCursor(NarrationCursor)
    case find(Bool)
    case findQuery(String)
    case findStep(Int)
    case found([TextMatch], query: String)
}

func readerReduce(_ state: ReaderState, _ action: ReaderAction, document: ReaderDocument) -> ReaderState {
    var nextState = state

    switch action {
    case .opened:
        guard case let .jumping(targetPiece, _) = nextState.column else {
            return nextState
        }
        nextState.column = .laidOut
        nextState.scrollID = targetPiece

    case let .scrolled(pieceIndex):
        guard nextState.column == .laidOut else {
            return nextState
        }
        nextState.scrollID = pieceIndex
        if nextState.keepsPlace {
            nextState.keepsPlace = false
        } else if document.blocks.indices.contains(pieceIndex) {
            nextState.place = pieceIndex
            nextState.furthestPlace = max(nextState.furthestPlace ?? pieceIndex, pieceIndex)
        }

    case let .plate(plateAction):
        nextState.mode = plateReduce(nextState.mode, plateAction)

    case let .toggleSection(sectionIndex):
        guard document.holdsBlocks(sectionIndex) else {
            return nextState
        }
        if nextState.folded.remove(sectionIndex) == nil {
            nextState.folded.insert(sectionIndex)
        }

    case let .jumpToHeading(piece):
        guard document.blocks.indices.contains(piece),
              piece != document.repeatedTitle,
              case .heading = document.blocks[piece] else {
            return nextState
        }
        nextState.folded.subtract(document.headings(holding: piece))
        nextState.folded.remove(piece)
        nextState.column = .jumping(to: piece, hiding: false)

    case let .foldAll(closed):
        nextState.folded = closed ? document.collapsibleHeadings : []

    case let .readThrough(piece):
        guard nextState.showsLine, let activeLine = nextState.line else {
            return nextState
        }
        let visibleBlocks = document.visibleBlocks(folded: nextState.folded)
        let nextUnreadPiece = if let piece {
            visibleBlocks.first { $0 > piece }
        } else {
            visibleBlocks.last { $0 < activeLine.piece }
        }
        if let nextUnreadPiece {
            nextState.line = ReadingLine(piece: nextUnreadPiece, fraction: 0)
        } else if let piece {
            nextState.line = ReadingLine(piece: piece, fraction: 1)
        }

    case let .showLine(showsLine):
        nextState.showsLine = showsLine
        if showsLine,
           let fallbackPiece = nextState.place ?? document.visibleBlocks(folded: nextState.folded).first,
           nextState.line.map({ $0.piece < fallbackPiece }) ?? true {
            nextState.line = ReadingLine(piece: fallbackPiece, fraction: 0)
        }

    case let .moveLine(movedLine):
        let visibleBeforeMove = document.visibleBlocks(folded: nextState.folded)
        let previousPiece = nextState.line?.piece
        nextState.line = movedLine
        if let previousPiece, movedLine.piece > previousPiece {
            for blockIndex in visibleBeforeMove where blockIndex >= previousPiece && blockIndex <= movedLine.piece {
                if nextState.folded.contains(blockIndex) {
                    nextState.folded.remove(blockIndex)
                }
            }
        }
        if nextState.folded.contains(movedLine.piece) {
            nextState.folded.remove(movedLine.piece)
        }

    case .settleLine:
        if let activeLine = nextState.line, nextState.folded.contains(activeLine.piece) {
            nextState.folded.remove(activeLine.piece)
        }

    case .advanceLine:
        break

    case .speedReading(true):
        guard nextState.speedStart == nil else {
            return nextState
        }
        nextState.speedStart = if nextState.showsLine, let activeLine = nextState.line {
            activeLine
        } else {
            ReadingLine(piece: nextState.scrollID ?? nextState.place ?? 0, fraction: 0)
        }
        nextState.mode = .reading

    case .speedReading(false):
        nextState.speedStart = nil

    case let .speedRead(shownLine):
        let nextPlatePiece = shownLine.fraction >= 1
            ? document.plates.first { $0 > shownLine.piece }
            : nil
        let targetLine = nextPlatePiece.map { ReadingLine(piece: $0, fraction: 0) } ?? shownLine
        nextState.keepsPlace = false
        nextState.place = targetLine.piece
        nextState.furthestPlace = max(nextState.furthestPlace ?? targetLine.piece, targetLine.piece)
        if nextState.showsLine {
            nextState.line = targetLine
        }
        nextState.folded.subtract(document.headings(holding: targetLine.piece))
        nextState.column = .jumping(to: targetLine.piece, hiding: false)

    case let .narratedPiece(piece):
        guard document.blocks.indices.contains(piece) else {
            return nextState
        }
        nextState.folded.subtract(document.headings(holding: piece))
        nextState.folded.remove(piece)
        nextState.keepsPlace = false
        nextState.place = piece
        nextState.furthestPlace = max(nextState.furthestPlace ?? piece, piece)
        if nextState.showsLine {
            nextState.line = ReadingLine(piece: piece, fraction: 0)
        }

    case let .narratedCursor(cursor):
        guard document.blocks.indices.contains(cursor.piece) else {
            return nextState
        }
        nextState.folded.subtract(document.headings(holding: cursor.piece))
        nextState.folded.remove(cursor.piece)
        nextState.keepsPlace = false
        nextState.place = cursor.piece
        nextState.furthestPlace = max(nextState.furthestPlace ?? cursor.piece, cursor.piece)
        if nextState.showsLine {
            nextState.line = ReadingLine(piece: cursor.piece, fraction: cursor.segmentFraction)
        }

    case .mark, .ask, .copyPrompt:
        break

    case .find(true):
        nextState.find = FindState()

    case .find(false):
        nextState.find = nil

    case let .findQuery(query):
        guard nextState.find != nil else {
            return nextState
        }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        nextState.find = FindState(query: query, result: trimmedQuery.isEmpty ? .idle : .searching)

    case let .findStep(step):
        guard case let .matches(matches, currentIndex)? = nextState.find?.result,
              !matches.isEmpty else {
            return nextState
        }
        let wrappedIndex = (currentIndex + step + matches.count) % matches.count
        nextState.find?.result = .matches(matches, current: wrappedIndex)

    case let .found(matches, query):
        guard nextState.find?.query == query else {
            return nextState
        }
        nextState.find?.result = .matches(matches, current: 0)
    }

    return nextState
}

enum NarrationScrollMode: Equatable {
    case following
    case detached
}

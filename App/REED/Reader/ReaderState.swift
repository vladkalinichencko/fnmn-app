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

    func applyNavigation(_ navAction: ReaderNavigation.Action) {
        var nav = ReaderNavigation.State(
            place: nextState.place,
            furthestPlace: nextState.furthestPlace,
            scrollID: nextState.scrollID,
            column: nextState.column,
            keepsPlace: nextState.keepsPlace
        )
        ReaderNavigation.reduce(&nav, action: navAction)
        nextState.place = nav.place
        nextState.furthestPlace = nav.furthestPlace
        nextState.scrollID = nav.scrollID
        nextState.column = nav.column
        nextState.keepsPlace = nav.keepsPlace
    }

    func applyLine(_ lineAction: ReaderLine.Action) {
        var lineState = ReaderLine.State(showsLine: nextState.showsLine, line: nextState.line)
        ReaderLine.reduce(&lineState, action: lineAction)
        nextState.showsLine = lineState.showsLine
        nextState.line = lineState.line
    }

    switch action {
    case .opened:
        applyNavigation(.opened)

    case let .scrolled(pieceIndex):
        applyNavigation(.scrolled(pieceIndex, validBlockIndices: document.blocks.indices))

    case let .plate(plateAction):
        PlateMode.reduce(&nextState.mode, action: plateAction)

    case let .toggleSection(sectionIndex):
        ReaderFold.reduce(&nextState.folded, action: .toggle(sectionIndex, document: document))

    case let .jumpToHeading(piece):
        guard document.blocks.indices.contains(piece),
              piece != document.repeatedTitle,
              case .heading = document.blocks[piece] else {
            return nextState
        }
        ReaderFold.reduce(&nextState.folded, action: .reveal(piece, document: document, removeSelf: true))
        applyNavigation(.jumpTo(piece, hiding: false))

    case let .foldAll(closed):
        ReaderFold.reduce(&nextState.folded, action: .foldAll(closed, document: document))

    case let .readThrough(piece):
        let visibleBlocks = document.visibleBlocks(folded: nextState.folded)
        applyLine(.readThrough(piece, visibleBlocks: visibleBlocks))

    case let .showLine(showsLine):
        let fallback = nextState.place ?? document.visibleBlocks(folded: nextState.folded).first
        applyLine(.show(showsLine, fallbackPiece: fallback))

    case let .moveLine(movedLine):
        let visibleBeforeMove = document.visibleBlocks(folded: nextState.folded)
        let previousPiece = nextState.line?.piece
        applyLine(.move(movedLine))
        ReaderFold.reduce(
            &nextState.folded,
            action: .unfoldRange(previous: previousPiece, target: movedLine.piece, visibleBeforeMove: visibleBeforeMove)
        )

    case .settleLine:
        if let activeLine = nextState.line {
            ReaderFold.reduce(&nextState.folded, action: .unfoldIfFolded(activeLine.piece))
        }

    case .advanceLine, .mark, .ask, .copyPrompt:
        break

    case .speedReading(true):
        guard nextState.speedStart == nil else {
            return nextState
        }
        let startLine: ReadingLine = if nextState.showsLine, let activeLine = nextState.line {
            activeLine
        } else {
            ReadingLine(piece: nextState.scrollID ?? nextState.place ?? 0, fraction: 0)
        }
        ReaderSpeed.reduce(&nextState.speedStart, action: .enter(startLine: startLine))
        PlateMode.reduce(&nextState.mode, action: .done)

    case .speedReading(false):
        ReaderSpeed.reduce(&nextState.speedStart, action: .exit)

    case let .speedRead(shownLine):
        let targetLine = ReaderSpeed.resolvedLine(from: shownLine, in: document)
        applyNavigation(.advanceTo(targetLine.piece))
        applyLine(.syncIfVisible(targetLine))
        ReaderFold.reduce(&nextState.folded, action: .reveal(targetLine.piece, document: document, removeSelf: false))
        applyNavigation(.jumpTo(targetLine.piece, hiding: false))

    case let .narratedPiece(piece):
        guard document.blocks.indices.contains(piece) else {
            return nextState
        }
        ReaderFold.reduce(&nextState.folded, action: .reveal(piece, document: document, removeSelf: true))
        applyNavigation(.advanceTo(piece))
        applyLine(.syncIfVisible(ReadingLine(piece: piece, fraction: 0)))

    case let .narratedCursor(cursor):
        guard document.blocks.indices.contains(cursor.piece) else {
            return nextState
        }
        ReaderFold.reduce(&nextState.folded, action: .reveal(cursor.piece, document: document, removeSelf: true))
        applyNavigation(.advanceTo(cursor.piece))
        applyLine(.syncIfVisible(ReadingLine(piece: cursor.piece, fraction: cursor.segmentFraction)))

    case .find(true):
        ReaderFind.reduce(&nextState.find, action: .open)

    case .find(false):
        ReaderFind.reduce(&nextState.find, action: .close)

    case let .findQuery(query):
        ReaderFind.reduce(&nextState.find, action: .query(query))

    case let .findStep(step):
        ReaderFind.reduce(&nextState.find, action: .step(step))

    case let .found(matches, query):
        ReaderFind.reduce(&nextState.find, action: .found(matches, query: query))
    }

    return nextState
}

enum NarrationScrollMode: Equatable {
    case following
    case detached
}

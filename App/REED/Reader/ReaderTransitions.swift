import CorePrimitives
import Foundation
import REEDCore

enum ReaderNavigation: FeatureReducer {
    struct State: Equatable {
        var place: Int?
        var furthestPlace: Int?
        var scrollID: Int?
        var column: Column
        var keepsPlace: Bool
    }

    enum Action {
        case opened
        case scrolled(Int, validBlockIndices: Range<Int>)
        case jumpTo(Int, hiding: Bool)
        case advanceTo(Int)
    }

    static func reduce(_ state: inout State, action: Action) {
        switch action {
        case .opened:
            guard case let .jumping(targetPiece, _) = state.column else {
                return
            }
            state.column = .laidOut
            state.scrollID = targetPiece

        case let .scrolled(pieceIndex, validBlockIndices):
            guard state.column == .laidOut else {
                return
            }
            state.scrollID = pieceIndex
            if state.keepsPlace {
                state.keepsPlace = false
            } else if validBlockIndices.contains(pieceIndex) {
                state.place = pieceIndex
                state.furthestPlace = max(state.furthestPlace ?? pieceIndex, pieceIndex)
            }

        case let .jumpTo(piece, hiding):
            state.column = .jumping(to: piece, hiding: hiding)

        case let .advanceTo(piece):
            state.keepsPlace = false
            state.place = piece
            state.furthestPlace = max(state.furthestPlace ?? piece, piece)
        }
    }
}

enum ReaderFold: FeatureReducer {
    enum Action {
        case toggle(Int, document: ReaderDocument)
        case foldAll(Bool, document: ReaderDocument)
        case reveal(Int, document: ReaderDocument, removeSelf: Bool)
        case unfoldRange(previous: Int?, target: Int, visibleBeforeMove: [Int])
        case unfoldIfFolded(Int)
    }

    static func reduce(_ state: inout Set<Int>, action: Action) {
        switch action {
        case let .toggle(sectionIndex, document):
            guard document.holdsBlocks(sectionIndex) else {
                return
            }
            if state.remove(sectionIndex) == nil {
                state.insert(sectionIndex)
            }

        case let .foldAll(closed, document):
            state = closed ? document.collapsibleHeadings : []

        case let .reveal(piece, document, removeSelf):
            state.subtract(document.headings(holding: piece))
            if removeSelf {
                state.remove(piece)
            }

        case let .unfoldRange(previousPiece, targetPiece, visibleBeforeMove):
            if let previousPiece, targetPiece > previousPiece {
                for blockIndex in visibleBeforeMove where blockIndex >= previousPiece && blockIndex <= targetPiece {
                    state.remove(blockIndex)
                }
            }
            state.remove(targetPiece)

        case let .unfoldIfFolded(piece):
            state.remove(piece)
        }
    }
}

enum ReaderLine: FeatureReducer {
    struct State: Equatable {
        var showsLine: Bool
        var line: ReadingLine?
    }

    enum Action {
        case show(Bool, fallbackPiece: Int?)
        case readThrough(Int?, visibleBlocks: [Int])
        case move(ReadingLine)
        case syncIfVisible(ReadingLine)
    }

    static func reduce(_ state: inout State, action: Action) {
        switch action {
        case let .show(showsLine, fallbackPiece):
            state.showsLine = showsLine
            if showsLine,
               let fallbackPiece,
               state.line.map({ $0.piece < fallbackPiece }) ?? true {
                state.line = ReadingLine(piece: fallbackPiece, fraction: 0)
            }

        case let .readThrough(piece, visibleBlocks):
            guard state.showsLine, let activeLine = state.line else {
                return
            }
            let nextUnreadPiece = if let piece {
                visibleBlocks.first { $0 > piece }
            } else {
                visibleBlocks.last { $0 < activeLine.piece }
            }
            if let nextUnreadPiece {
                state.line = ReadingLine(piece: nextUnreadPiece, fraction: 0)
            } else if let piece {
                state.line = ReadingLine(piece: piece, fraction: 1)
            }

        case let .move(movedLine):
            state.line = movedLine

        case let .syncIfVisible(targetLine):
            if state.showsLine {
                state.line = targetLine
            }
        }
    }
}

enum ReaderSpeed: FeatureReducer {
    enum Action {
        case enter(startLine: ReadingLine)
        case exit
    }

    static func reduce(_ state: inout ReadingLine?, action: Action) {
        switch action {
        case let .enter(startLine):
            if state == nil {
                state = startLine
            }
        case .exit:
            state = nil
        }
    }

    static func resolvedLine(from shownLine: ReadingLine, in document: ReaderDocument) -> ReadingLine {
        let nextPlatePiece = shownLine.fraction >= 1
            ? document.plates.first { $0 > shownLine.piece }
            : nil
        return nextPlatePiece.map { ReadingLine(piece: $0, fraction: 0) } ?? shownLine
    }
}

enum ReaderFind: FeatureReducer {
    enum Action {
        case open
        case close
        case query(String)
        case step(Int)
        case found([TextMatch], query: String)
    }

    static func reduce(_ state: inout FindState?, action: Action) {
        switch action {
        case .open:
            state = FindState()

        case .close:
            state = nil

        case let .query(query):
            guard state != nil else {
                return
            }
            let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            state = FindState(query: query, result: trimmedQuery.isEmpty ? .idle : .searching)

        case let .step(step):
            guard case let .matches(matches, currentIndex)? = state?.result,
                  !matches.isEmpty else {
                return
            }
            let wrappedIndex = (currentIndex + step + matches.count) % matches.count
            state?.result = .matches(matches, current: wrappedIndex)

        case let .found(matches, query):
            guard state?.query == query else {
                return
            }
            state?.result = .matches(matches, current: 0)
        }
    }
}

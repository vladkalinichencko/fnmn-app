import CorePrimitives
import REEDCore
import REEDDesignSystem
import SwiftUI

extension ReaderCoordinator {
    func perform(_ action: ReaderAction, from previousState: ReaderState, to nextState: ReaderState) {
        switch action {
        case .scrolled, .mark, .readThrough, .showLine, .moveLine, .settleLine:
            performProgressAndLineEffect(action, from: previousState, to: nextState)
        case .ask, .copyPrompt, .opened, .plate, .advanceLine, .toggleSection, .foldAll, .jumpToHeading:
            performNavigationEffect(action, from: previousState, to: nextState)
        case .speedReading, .find, .findQuery, .findStep, .found, .speedRead, .narratedPiece, .narratedCursor:
            performSearchAndPlaybackEffect(action, from: previousState, to: nextState)
        }
    }

    private func performProgressAndLineEffect(
        _ action: ReaderAction,
        from previousState: ReaderState,
        to nextState: ReaderState
    ) {
        switch action {
        case .scrolled:
            guard let scrolledPlace = nextState.place, scrolledPlace != previousState.place else {
                return
            }
            savePlace(scrolledPlace)

        case let .mark(command, target):
            let change: LibraryChange = switch command {
            case let .mark(mark): .mark(mark, target)
            case let .unmark(mark): .unmark(mark, target)
            }
            Task {
                await library.apply(change)
            }

        case let .readThrough(piece):
            let visibleBlocks = document.visibleBlocks(folded: nextState.folded)
            let reachedEnd = piece.map { markedPiece in
                !visibleBlocks.contains { $0 > markedPiece }
            } ?? false
            if nextState.showsLine {
                if nextState.line != previousState.line {
                    library.apply(.line(nextState.line, itemID: materialID))
                }
            } else {
                withAnimation(REEDMotion.smooth) {
                    library.apply(.readThrough(piece: piece, itemID: materialID))
                }
            }
            if reachedEnd {
                withAnimation(REEDMotion.smooth) {
                    library.apply(.setRead(true, itemID: materialID))
                }
            }
            savePlace(nextState.place)

        case .showLine:
            if nextState.line != previousState.line {
                library.apply(.line(nextState.line, itemID: materialID))
            }
            savePlace(nextState.place)

        case .moveLine:
            if nextState.folded != previousState.folded {
                library.apply(.fold(nextState.folded.sorted(), itemID: materialID))
            }

        case .settleLine:
            let shouldScroll = movedLineSinceSettle
            movedLineSinceSettle = false
            if nextState.folded != previousState.folded {
                library.apply(.fold(nextState.folded.sorted(), itemID: materialID))
            }
            if nextState.line != library.progress.lines[materialID] {
                library.apply(.line(nextState.line, itemID: materialID))
                savePlace(nextState.place)
            }
            if shouldScroll, isNarrationActive, let activeLine = nextState.line {
                setNarrationFollowing()
                onNarrationSeek?(activeLine.piece, activeLine.fraction)
            }

        default:
            break
        }
    }

    private func performNavigationEffect(
        _ action: ReaderAction,
        from previousState: ReaderState,
        to nextState: ReaderState
    ) {
        switch action {
        case let .ask(passage, piece):
            ChatGPTHandoff.copyAndOpen(title: title, passage: passage, context: document.promptContext(at: piece))

        case let .copyPrompt(passage, piece):
            ChatGPTHandoff.remember(title: title, passage: passage, context: document.promptContext(at: piece))

        case .opened:
            guard nextState != previousState, let scrollTarget = nextState.scrollID else {
                return
            }
            scroll(scrollTarget, .top)

        case .plate, .advanceLine:
            break

        case .toggleSection, .foldAll:
            if case .toggleSection = action {
                suppressTapAdvance()
            }
            guard nextState.folded != previousState.folded else {
                return
            }
            library.apply(.fold(nextState.folded.sorted(), itemID: materialID))
            if let currentPlace = nextState.place,
               !visible.contains(currentPlace),
               let fallbackTarget = current(in: visible) {
                scroll(fallbackTarget, .top)
            }

        case .jumpToHeading:
            guard nextState != previousState else {
                return
            }
            if nextState.folded != previousState.folded {
                library.apply(.fold(nextState.folded.sorted(), itemID: materialID))
            }
            if nextState.opening != nil {
                Task {
                    await Task.yield()
                    self.send(.opened)
                }
            }

        default:
            break
        }
    }

    private func performSearchAndPlaybackEffect(
        _ action: ReaderAction,
        from previousState: ReaderState,
        to nextState: ReaderState
    ) {
        switch action {
        case .speedReading:
            break

        case .find, .findQuery:
            searchJob.cancel()
            guard let find = nextState.find, find.result == .searching else {
                return
            }
            searchJob.replace { [weak self, searchableText] in
                let matches = await ReadingSearch.matches(of: find.query, in: searchableText.value)
                if !Task.isCancelled {
                    self?.send(.found(matches, query: find.query))
                }
            }

        case .findStep, .found:
            guard let findState = nextState.find, let currentMatchIndex = findState.current else {
                return
            }
            scroll(findState.matches[currentMatchIndex].piece, .top)

        case .speedRead:
            guard nextState != previousState else {
                return
            }
            if nextState.line != previousState.line {
                library.apply(.line(nextState.line, itemID: materialID))
            }
            if nextState.folded != previousState.folded {
                library.apply(.fold(nextState.folded.sorted(), itemID: materialID))
            }
            savePlace(nextState.place)
            if nextState.opening != nil {
                Task {
                    await Task.yield()
                    self.send(.opened)
                }
            }

        case let .narratedPiece(piece):
            handleNarratedTarget(
                ReadingLine(piece: piece, fraction: 0),
                from: previousState,
                to: nextState
            )

        case let .narratedCursor(cursor):
            handleNarratedTarget(
                ReadingLine(piece: cursor.piece, fraction: cursor.segmentFraction),
                from: previousState,
                to: nextState
            )

        default:
            break
        }
    }

    private func handleNarratedTarget(
        _ targetLine: ReadingLine,
        from previousState: ReaderState,
        to nextState: ReaderState
    ) {
        let pieceChanged = targetLine.piece != lastSavedNarrationPiece
        updateNarratedCursor(piece: targetLine.piece, fraction: targetLine.fraction)

        let foldedChanged = nextState.folded != previousState.folded
        if foldedChanged {
            library.apply(.fold(nextState.folded.sorted(), itemID: materialID))
        }
        if pieceChanged {
            lastSavedNarrationPiece = targetLine.piece
            if nextState.line != previousState.line {
                library.apply(.line(nextState.line, itemID: materialID))
            }
            savePlace(nextState.place)
        }
        guard narrationScrollMode == .following else {
            return
        }
        scrollToNarrationTarget(targetLine, foldedChanged: foldedChanged)
    }

    func savePlace(_ place: Int?) {
        let readPieceFromLine = state.line.map { $0.fraction >= 1 ? $0.piece : $0.piece - 1 }
        let furthestReadPiece = if state.showsLine, let readPieceFromLine {
            readPieceFromLine
        } else {
            [place, library.progress.readThrough[materialID], readPieceFromLine].compactMap { $0 }.max() ?? -1
        }
        let position = place.map(ReadingPosition.piece) ?? library.position(of: materialID) ?? .piece(0)
        let progress = Double(furthestReadPiece + 1) / Double(max(document.blocks.count, 1))
        library.apply(.savePosition(position, itemID: materialID, progress: progress))
    }
}

extension ReaderCoordinator: PlateHost {
    func plateTarget(for blockIndex: Int) -> AnnotationTarget {
        let blockText: String
        if document.blocks.indices.contains(blockIndex),
           case let .text(markdown) = document.blocks[blockIndex] {
            blockText = plainText(markdown)
        } else {
            blockText = ""
        }
        return target(blockIndex, text: blockText)
    }

    func sendPlate(_ action: PlateAction) {
        send(.plate(action))
    }

    func sendReadThrough(_ blockIndex: Int?) {
        send(.readThrough(blockIndex))
    }

    func seekNarration(at blockIndex: Int, fraction: Double) {
        guard canSeekOnNarrationTap() else {
            return
        }
        seekNarration(toPiece: blockIndex, fraction: fraction)
    }
}

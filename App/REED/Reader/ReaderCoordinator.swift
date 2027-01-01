import REEDCore
import SwiftUI
import REEDDesignSystem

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

@MainActor @Observable
final class ReaderCoordinator {
    static let tapAdvanceViewportFraction: CGFloat = REEDMetrics.readingAnchorFraction
    static let tapAdvanceDuration: TimeInterval = 0.14
    static let tapAdvanceAnimation = Animation.timingCurve(0, 0, 0.58, 1, duration: tapAdvanceDuration)

    static func scrollTargetY(
        forLineY lineY: CGFloat,
        viewportHeight: CGFloat,
        viewportFraction: CGFloat
    ) -> CGFloat {
        lineY - max(viewportHeight, 0) * viewportFraction
    }

    static func clampedContentOffsetY(
        forTargetY targetY: CGFloat,
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat
    ) -> CGFloat {
        let minOffsetY = -topInset
        let maxOffsetY = max(contentHeight + bottomInset - viewportHeight, minOffsetY)
        return min(max(targetY - topInset, minOffsetY), maxOffsetY)
    }

    let document: ReaderDocument
    let materialID: String
    let title: String
    let source: SourceRef?
    let baseURL: URL
    let kind: REEDCore.Material.Kind
    private(set) var state: ReaderState
    private(set) var visible: [Int]
    private(set) var findsByPiece: [Int: [TextSpan]] = [:]
    private(set) var lineLayoutTick = 0
    @ObservationIgnored var setDirectLineY: ((CGFloat?, Bool) -> Void)?
    private(set) var isNarrationActive = false
    private(set) var narrationScrollMode = NarrationScrollMode.following
    private(set) var narratedPiece: Int?
    var isContentsOpen = false
    @ObservationIgnored var scroll: (Int, UnitPoint) -> Void = { _, _ in }
    @ObservationIgnored var scrollToY: ((CGFloat, CGFloat?, CGFloat?) -> Void)?
    @ObservationIgnored var cancelTapAdvanceScroll: (() -> Void)?
    @ObservationIgnored var viewportHeight: () -> CGFloat = { 0 }
    @ObservationIgnored var onNarrationSeek: ((Int, Double) -> Void)?
    @ObservationIgnored var lineGripFrame: CGRect?
    @ObservationIgnored private(set) var revealed: Set<Int> = []
    @ObservationIgnored private(set) var rows: [Int: CGRect] = [:]
    @ObservationIgnored private(set) var shown: Set<Int> = []
    @ObservationIgnored private var textLines: [ClosedRange<Double>] = []
    @ObservationIgnored private var textLinesByPiece: [Int: [ClosedRange<Double>]] = [:]
    @ObservationIgnored private var stopsByPiece: [Int: BlockStops] = [:]
    @ObservationIgnored private var movedLineSinceSettle = false
    @ObservationIgnored private var tapAdvanceSuppressedUntil: Date?
    @ObservationIgnored private var lastNarratedStop: Int?
    @ObservationIgnored private var lastSavedNarrationPiece: Int?
    @ObservationIgnored private var lastNarratedFraction: Double = 0
    @ObservationIgnored private let library: LibraryModel
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private lazy var searchableText = Task.detached(priority: .userInitiated) { [document, plainText] in
        var texts: [Int: String] = [:]
        for (piece, block) in document.blocks.enumerated() {
            if case let .text(markdown) = block {
                texts[piece] = plainText(markdown)
            }
        }
        return texts
    }
    @ObservationIgnored private let plainText: @Sendable (String) -> String
    @ObservationIgnored private let headingTitles: [Int: String]

    init(
        document: ReaderDocument,
        materialID: String,
        title: String,
        source: SourceRef?,
        baseURL: URL,
        kind: REEDCore.Material.Kind,
        place: Int?,
        opening: Int?,
        showsLine: Bool,
        library: LibraryModel,
        plainText: @escaping @Sendable (String) -> String
    ) {
        self.document = document
        self.materialID = materialID
        self.title = title
        self.source = source
        self.baseURL = baseURL
        self.kind = kind
        self.plainText = plainText
        self.library = library

        var resolvedHeadings: [Int: String] = [:]
        for heading in document.headings {
            resolvedHeadings[heading.piece] = plainText(heading.title)
        }
        headingTitles = resolvedHeadings

        state = ReaderState(place: place, furthestPlace: place, keepsPlace: opening != place)
        visible = []

        let savedFoldedHeadings = library.progress.folded[materialID].map(Set.init) ?? document.collapsibleHeadings
        state.folded = opening.map { anchorPiece in
            savedFoldedHeadings
                .subtracting(document.headings(holding: anchorPiece))
                .union(document.headings(endingAbove: anchorPiece))
        } ?? savedFoldedHeadings

        visible = document.visibleBlocks(folded: state.folded)

        if let initialScrollTarget = opening.flatMap({ readingPlaceTarget(place: $0, visible: visible) }) {
            state.column = .jumping(to: initialScrollTarget, hiding: true)
        }

        state.line = library.progress.lines[materialID]
        state = readerReduce(state, .showLine(showsLine), document: document)
    }

    func send(_ action: ReaderAction) {
        if case .advanceLine = action {
            advanceReadingLine()
            return
        }

        let previousState = state
        let nextState = readerReduce(state, action, document: document)

        if nextState.folded != previousState.folded {
            let updatedVisibleBlocks = document.visibleBlocks(folded: nextState.folded)
            revealed = Set(updatedVisibleBlocks).subtracting(visible)
            visible = updatedVisibleBlocks
            rebuildAllStops()
        } else {
            revealed = []
        }

        let nextMatches = nextState.find?.matches ?? []
        let previousMatches = previousState.find?.matches ?? []
        if nextMatches != previousMatches {
            findsByPiece = Self.indexMatches(nextMatches)
        }

        if case .moveLine = action, nextState != previousState {
            cancelTapAdvanceScroll?()
            movedLineSinceSettle = true
        }

        if nextState != previousState {
            withAnimation(animation(for: action)) {
                state = nextState
            }
        }

        perform(action, from: previousState, to: nextState)
    }

    func headingTitle(at piece: Int) -> String? {
        headingTitles[piece]
    }

    func sectionTitle(before blockIndex: Int) -> String {
        guard let heading = document.heading(before: blockIndex),
              heading.index != document.repeatedTitle else {
            return title
        }

        return headingTitles[heading.index] ?? plainText(heading.title)
    }

    private static func indexMatches(_ matches: [TextMatch]) -> [Int: [TextSpan]] {
        var indexed: [Int: [TextSpan]] = [:]

        for match in matches {
            indexed[match.piece, default: []].append(match.span)
        }

        return indexed
    }

    var passedHeading: (index: Int, title: String)? {
        state.scrollID.flatMap { document.heading(before: $0) }.flatMap { $0.index == document.repeatedTitle ? nil : $0 }
    }

    var activeHeading: Int? {
        if let passed = passedHeading {
            return passed.index
        }
        if let top = state.scrollID, document.headings.contains(where: { $0.piece == top }) {
            return top
        }
        return nil
    }

    func current(in visible: [Int]) -> Int? {
        readingPlaceTarget(place: state.place, visible: visible)
    }

    var tracksLineLayout: Bool {
        state.showsLine || isNarrationActive
    }

    func setNarrationActive(_ active: Bool) {
        guard active != isNarrationActive else {
            return
        }
        isNarrationActive = active
        if active {
            narrationScrollMode = .following
            lastNarratedStop = nil
            lastSavedNarrationPiece = nil
            lastNarratedFraction = 0
            lineLayoutTick &+= 1
        } else {
            narrationScrollMode = .following
            narratedPiece = nil
            lastNarratedStop = nil
            lastSavedNarrationPiece = nil
            lastNarratedFraction = 0
        }
    }

    func noteUserScroll() {
        cancelTapAdvanceScroll?()
        guard isNarrationActive, narrationScrollMode != .detached else {
            return
        }
        narrationScrollMode = .detached
    }

    func resumeNarrationAutoScroll() {
        guard isNarrationActive else {
            return
        }
        narrationScrollMode = .following
        lastNarratedStop = nil
        if let narratedPiece {
            scrollToNarrationTarget(
                ReadingLine(piece: narratedPiece, fraction: lastNarratedFraction),
                foldedChanged: false
            )
        }
    }

    func seekNarration(toPiece piece: Int, fraction: Double = 0) {
        guard isNarrationActive, document.blocks.indices.contains(piece) else {
            return
        }
        let clampedFraction = min(max(fraction, 0), 1)
        narrationScrollMode = .following
        lastNarratedStop = nil
        onNarrationSeek?(piece, clampedFraction)
    }

    func canSeekOnNarrationTap() -> Bool {
        guard isNarrationActive, state.mode == .reading else {
            return false
        }
        if let suppressedUntil = tapAdvanceSuppressedUntil, Date.now < suppressedUntil {
            return false
        }
        return true
    }

    func returnTarget(minimumBlockDistance: Int = 3) -> ReturnTarget? {
        guard state.column == .laidOut,
              let currentScroll = state.scrollID,
              let currentVisibleIndex = visible.firstIndex(of: currentScroll) else {
            return nil
        }

        let rawAnchor: Int?
        if isNarrationActive, narrationScrollMode == .detached, let narratedPiece {
            rawAnchor = narratedPiece
        } else if state.showsLine, let activeLine = state.line {
            rawAnchor = activeLine.piece
        } else if let readThroughPiece = library.progress.readThrough[materialID] {
            rawAnchor = visible.first { $0 > readThroughPiece } ?? readThroughPiece
        } else if let currentPlace = state.place, currentPlace != currentScroll {
            rawAnchor = currentPlace
        } else {
            rawAnchor = state.furthestPlace
        }

        guard let anchorPiece = rawAnchor,
              let targetPiece = readingPlaceTarget(place: anchorPiece, visible: visible),
              let targetVisibleIndex = visible.firstIndex(of: targetPiece) else {
            return nil
        }

        let blockDelta = targetVisibleIndex - currentVisibleIndex
        guard isNarrationActive && narrationScrollMode == .detached || abs(blockDelta) > minimumBlockDistance else {
            return nil
        }
        return ReturnTarget(piece: targetPiece, direction: blockDelta < 0 ? .up : .down)
    }

    func target(_ piece: Int, text: String, quote: String? = nil) -> AnnotationTarget {
        let span = quote.flatMap { quote -> TextSpan? in
            let found = (text as NSString).range(of: quote)
            return found.location == NSNotFound ? nil : TextSpan(start: found.location, length: found.length)
        }
        return AnnotationTarget(materialID: materialID, piece: piece, text: text, span: span)
    }

    func normalizedLine(_ line: ReadingLine) -> ReadingLine {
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

    func y(of line: ReadingLine) -> CGFloat? {
        _ = lineLayoutTick
        let visibleBlocks = visible

        guard visibleBlocks.contains(line.piece) else {
            return visibleBlocks
                .last { $0 < line.piece }
                .flatMap { shown.contains($0) ? rows[$0] : nil }
                .map { $0.maxY - REEDSpacing.gap / 2 }
        }

        guard let blockStops = stops(of: line.piece) else {
            return nil
        }
        let resolvedLine = normalizedLine(line)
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

    func line(near y: CGFloat) -> ReadingLine? {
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

    func suppressTapAdvance() {
        tapAdvanceSuppressedUntil = Date.now.addingTimeInterval(0.35)
    }

    func canAdvanceOnTap() -> Bool {
        guard state.showsLine, state.mode == .reading else {
            return false
        }
        if let suppressedUntil = tapAdvanceSuppressedUntil, Date.now < suppressedUntil {
            return false
        }
        return true
    }

    private func advanceReadingLine() {
        guard state.showsLine,
              state.mode == .reading,
              let currentLine = state.line,
              let rawTargetLine = nextLine(after: currentLine) else {
            return
        }
        let previousLineY = y(of: currentLine)
        let targetLine = normalizedLine(rawTargetLine)
        movedLineSinceSettle = false

        let previousState = state
        let nextState = readerReduce(state, .moveLine(targetLine), document: document)

        if nextState.folded != previousState.folded {
            let updatedVisibleBlocks = document.visibleBlocks(folded: nextState.folded)
            revealed = Set(updatedVisibleBlocks).subtracting(visible)
            visible = updatedVisibleBlocks
            rebuildAllStops()
        } else {
            revealed = []
        }

        if nextState != previousState {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if let previousLineY {
                    setDirectLineY?(previousLineY, true)
                }
                state = nextState
            }
        }

        if nextState.folded != previousState.folded {
            library.apply(.fold(nextState.folded.sorted(), itemID: materialID))
        }
        if nextState.line != library.progress.lines[materialID] {
            library.apply(.line(nextState.line, itemID: materialID))
            savePlace(nextState.place)
        }
        if isNarrationActive {
            narrationScrollMode = .following
            lastNarratedStop = nil
            onNarrationSeek?(targetLine.piece, targetLine.fraction)
        }
        scrollLine(
            targetLine,
            viewportFraction: Self.tapAdvanceViewportFraction,
            fromLineY: previousLineY
        )
    }

    private func scrollToNarrationTarget(_ targetLine: ReadingLine, foldedChanged: Bool) {
        let allStops = lineStops()
        let resolvedStop = stopIndex(of: targetLine, in: allStops)
        if let resolvedStop, resolvedStop == lastNarratedStop {
            return
        }
        lastNarratedStop = resolvedStop

        let performScroll = { [weak self] in
            guard let self else {
                return
            }
            self.scrollLine(targetLine, viewportFraction: Self.tapAdvanceViewportFraction)
        }

        if foldedChanged {
            Task { @MainActor in
                await Task.yield()
                performScroll()
            }
        } else {
            performScroll()
        }
    }

    func scrollToReadingLine(_ line: ReadingLine) {
        scrollLine(line, viewportFraction: REEDMetrics.readingAnchorFraction)
    }

    private func scrollLine(
        _ activeLine: ReadingLine,
        viewportFraction: CGFloat,
        fromLineY: CGFloat? = nil
    ) {
        if let scrollToY, let lineY = y(of: activeLine) {
            let targetY = Self.scrollTargetY(
                forLineY: lineY,
                viewportHeight: viewportHeight(),
                viewportFraction: viewportFraction
            )
            scrollToY(targetY, fromLineY, lineY)
        } else {
            setDirectLineY?(nil, false)
            let targetPiece = activeLine.fraction >= 1
                ? (visible.first { $0 > activeLine.piece } ?? activeLine.piece)
                : activeLine.piece
            withAnimation(REEDMotion.smooth) {
                scroll(targetPiece, REEDMetrics.readingAnchor)
            }
        }
    }

    private struct LineStop {
        let line: ReadingLine
        let range: ClosedRange<Double>
    }

    private func lineStops() -> [LineStop] {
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

    private func stopIndex(of line: ReadingLine, in allStops: [LineStop]) -> Int? {
        guard let lineY = y(of: line).map(Double.init) else {
            return nil
        }
        let stopDistance = { (stopRange: ClosedRange<Double>) in
            abs(min(max(lineY, stopRange.lowerBound), stopRange.upperBound) - lineY)
        }
        return allStops.indices.min {
            stopDistance(allStops[$0].range) < stopDistance(allStops[$1].range)
        }
    }

    func stop(of line: ReadingLine) -> Int? {
        stopIndex(of: line, in: lineStops())
    }

    private func nextLine(after currentLine: ReadingLine) -> ReadingLine? {
        let allStops = lineStops()
        if let currentIndex = stopIndex(of: currentLine, in: allStops) {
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

    private func rebuildStop(for piece: Int) {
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
            inside: piece == visible.last ? insideStops + [bottomEdge...bottomEdge] : insideStops,
            hasMeasuredLines: !isTextBlock || !matchingTextLines.isEmpty
        )
    }

    private func rebuildAllStops() {
        textLinesByPiece.removeAll(keepingCapacity: true)
        stopsByPiece.removeAll(keepingCapacity: true)
        for piece in rows.keys {
            rebuildStop(for: piece)
        }
    }

    private struct BlockStops {
        let piece: Int
        let row: CGRect
        let top: Double
        let inside: [ClosedRange<Double>]
        let hasMeasuredLines: Bool
    }

    func rowChanged(_ index: Int, _ row: CGRect) {
        guard rows[index] != row else {
            return
        }
        rows[index] = row
        rebuildStop(for: index)
        if tracksLineLayout {
            lineLayoutTick &+= 1
        }
    }

    func shownChanged(_ blocks: [Int]) {
        let blocks = Set(blocks)
        guard blocks != shown else {
            return
        }
        shown = blocks
        for piece in blocks where rows[piece] != nil && stopsByPiece[piece] == nil {
            rebuildStop(for: piece)
        }
        if tracksLineLayout {
            lineLayoutTick &+= 1
        }
    }

    func textLinesChanged(_ lines: [ClosedRange<CGFloat>]) {
        guard tracksLineLayout else {
            return
        }

        let merged = ReadingLine.merged(lines.map { Double($0.lowerBound)...Double($0.upperBound) })
        guard merged != textLines else {
            return
        }

        textLines = merged
        rebuildAllStops()
        lineLayoutTick &+= 1
    }

    private func animation(for action: ReaderAction) -> Animation? {
        switch action {
        case .plate:
            .snappy
        case .readThrough:
            REEDMotion.smooth
        case .toggleSection,
             .jumpToHeading,
             .foldAll,
             .opened,
             .scrolled,
             .mark,
             .showLine,
             .moveLine,
             .settleLine,
             .advanceLine,
             .ask,
             .copyPrompt,
             .speedReading,
             .speedRead,
             .narratedPiece,
             .narratedCursor,
             .find,
             .findQuery,
             .findStep,
             .found:
            nil
        }
    }

    private func perform(_ action: ReaderAction, from previousState: ReaderState, to nextState: ReaderState) {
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
            Task { await library.apply(change) }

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
                narrationScrollMode = .following
                lastNarratedStop = nil
                onNarrationSeek?(activeLine.piece, activeLine.fraction)
            }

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

        case .speedReading:
            break

        case .find, .findQuery:
            searchTask?.cancel()
            guard let find = nextState.find, find.result == .searching else {
                return
            }
            searchTask = Task { [weak self, searchableText] in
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
        }
    }

    private func handleNarratedTarget(
        _ targetLine: ReadingLine,
        from previousState: ReaderState,
        to nextState: ReaderState
    ) {
        let pieceChanged = targetLine.piece != lastSavedNarrationPiece
        narratedPiece = targetLine.piece
        lastNarratedFraction = targetLine.fraction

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

    private func savePlace(_ place: Int?) {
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

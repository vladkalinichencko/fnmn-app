import CorePrimitives
import REEDCore
import SwiftUI
import REEDDesignSystem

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
    @ObservationIgnored private var lineGeometry: ReadingLineGeometry
    var rows: [Int: CGRect] {
        lineGeometry.rows
    }
    var shown: Set<Int> {
        lineGeometry.shown
    }
    @ObservationIgnored var movedLineSinceSettle = false
    @ObservationIgnored private var tapAdvanceSuppressedUntil: Date?
    @ObservationIgnored private var lastNarratedStop: Int?
    @ObservationIgnored var lastSavedNarrationPiece: Int?
    @ObservationIgnored private var lastNarratedFraction: Double = 0
    @ObservationIgnored let library: LibraryModel
    @ObservationIgnored let searchJob = LatestTask()
    @ObservationIgnored lazy var searchableText = Task.detached(priority: .userInitiated) { [document, plainText] in
        var texts: [Int: String] = [:]
        for (piece, block) in document.blocks.enumerated() {
            if case let .text(markdown) = block {
                texts[piece] = plainText(markdown)
            }
        }
        return texts
    }
    @ObservationIgnored let plainText: @Sendable (String) -> String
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
        self.lineGeometry = ReadingLineGeometry(document: document)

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
            lineGeometry.rebuildAllStops(visible: visible)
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
        lineGeometry.normalizedLine(line, visible: visible)
    }

    func y(of line: ReadingLine) -> CGFloat? {
        _ = lineLayoutTick
        return lineGeometry.y(of: line, visible: visible)
    }

    func line(near y: CGFloat) -> ReadingLine? {
        lineGeometry.line(near: y, visible: visible)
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
              let rawTargetLine = lineGeometry.nextLine(after: currentLine, visible: visible) else {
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
            lineGeometry.rebuildAllStops(visible: visible)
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

    func setNarrationFollowing() {
        narrationScrollMode = .following
        lastNarratedStop = nil
    }

    func updateNarratedCursor(piece: Int, fraction: Double) {
        narratedPiece = piece
        lastNarratedFraction = fraction
    }

    func scrollToNarrationTarget(_ targetLine: ReadingLine, foldedChanged: Bool) {
        let allStops = lineGeometry.lineStops(visible: visible)
        let resolvedStop = lineGeometry.stopIndex(of: targetLine, in: allStops, visible: visible)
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

    func stop(of line: ReadingLine) -> Int? {
        lineGeometry.stop(of: line, visible: visible)
    }

    func rowChanged(_ index: Int, _ row: CGRect) {
        guard lineGeometry.rowChanged(index, row, visible: visible) else {
            return
        }
        if tracksLineLayout {
            lineLayoutTick &+= 1
        }
    }

    func shownChanged(_ blocks: [Int]) {
        guard lineGeometry.shownChanged(blocks, visible: visible) else {
            return
        }
        if tracksLineLayout {
            lineLayoutTick &+= 1
        }
    }

    func textLinesChanged(_ lines: [ClosedRange<CGFloat>]) {
        guard tracksLineLayout, lineGeometry.textLinesChanged(lines, visible: visible) else {
            return
        }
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
}

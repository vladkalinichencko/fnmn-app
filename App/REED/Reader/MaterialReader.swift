import REEDCore
import SwiftUI
import Textual
import REEDDesignSystem

struct MaterialReader: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ServerLink.self) private var server
    let reader: ReaderCoordinator
    var sourceURL: URL?
    @State private var narration: AudioNarrationPlayer?
    @AppStorage(ReaderAppearance.fontKey) private var readerFont = ReaderFont.system
    @State private var contentsPhase = ContentsPhase.closed
    @State private var contentsReveal: CGFloat = 0
    @State private var navTitleFrame: CGRect = .zero
    @State private var visibleHeadingFrames: [Int: CGRect] = [:]
    @State private var contentsHeadingFrames: [ContentsTitleTarget: CGRect] = [:]
    @State private var contentsHeadingMeta: [ContentsTitleTarget: ContentsTitleMeta] = [:]
    @State private var flightOrigin: CGPoint = .zero
    @State private var hasSettledContentsScroll = false
    @State private var isTitleFlightActive = false
    @State private var titleFlights: [TitleFlight] = []
    @State private var contentsFallbackTask: Task<Void, Never>?
    @State private var contentsAnimationTask: Task<Void, Never>?
    @State private var contentsTransitionID = 0

    private static let contentsAnimation = Animation.spring(duration: 0.26, bounce: 0.0)
    private static let contentsCloseAnimation = Animation.spring(duration: 0.2, bounce: 0.0)
    private static let contentsMaxBlur: CGFloat = 12
    private static let contentsBackgroundOpacityDrop: CGFloat = 0.56

    private var isContentsMounted: Bool {
        contentsPhase != .closed
    }

    private var showsContents: Bool {
        contentsPhase == .open
    }

    private var navTitleTarget: ContentsTitleTarget {
        if let passedHeading = reader.passedHeading {
            return .heading(passedHeading.index)
        }
        return .articleTitle
    }

    private var activeTitleFlights: [TitleFlight] {
        guard isContentsMounted else {
            return []
        }

        let headings = reader.document.headings
        let headingPositions = Dictionary(
            uniqueKeysWithValues: headings.enumerated().map { index, heading in
                (heading.piece, index)
            }
        )
        let activeListIndex = reader.activeHeading.flatMap { headingPositions[$0] }
        let waveStartIndex = activeListIndex.map { max($0 - ContentsOverlay.leadRowsBeforeActive, 0) } ?? 0
        let waveCount = min(max(headings.count + 1 - waveStartIndex, 1), ContentsOverlay.maxWaveSteps)

        var flights: [TitleFlight] = []
        var claimedTargets: Set<ContentsTitleTarget> = []
        let minimumBodyY = navTitleFrame.width > 1 ? navTitleFrame.maxY + 8 : 0

        for heading in headings {
            guard let sourceFrame = visibleHeadingFrames[heading.piece],
                  sourceFrame.width > 1,
                  sourceFrame.height > 1,
                  sourceFrame.minY >= minimumBodyY else {
                continue
            }
            let target = ContentsTitleTarget.heading(heading.piece)
            guard let destinationFrame = contentsHeadingFrames[target],
                  destinationFrame.width > 1,
                  let destinationMeta = contentsHeadingMeta[target] else {
                continue
            }
            let headingIndex = headingPositions[heading.piece] ?? 0
            let waveIndex = max(headingIndex + 1 - waveStartIndex, 0)
            claimedTargets.insert(target)
            flights.append(
                TitleFlight(
                    id: target,
                    sourcePiece: heading.piece,
                    title: destinationMeta.title,
                    startFrame: sourceFrame.offsetBy(dx: -flightOrigin.x, dy: -flightOrigin.y),
                    endFrame: destinationFrame.offsetBy(dx: -flightOrigin.x, dy: -flightOrigin.y),
                    startFontSize: bodyHeadingFontSize(for: heading.level),
                    startWeight: .bold,
                    endFontSize: destinationMeta.fontSize,
                    endWeight: destinationMeta.weight,
                    startOpacity: 1,
                    endOpacity: destinationMeta.opacity,
                    waveIndex: waveIndex,
                    waveCount: waveCount
                )
            )
        }

        let topTarget = navTitleTarget
        if !claimedTargets.contains(topTarget),
           navTitleFrame.width > 1,
           let destinationFrame = contentsHeadingFrames[topTarget],
           destinationFrame.width > 1,
           let destinationMeta = contentsHeadingMeta[topTarget] {
            let topWaveIndex: Int
            if case let .heading(piece) = topTarget, let headingIndex = headingPositions[piece] {
                topWaveIndex = max(headingIndex + 1 - waveStartIndex, 0)
            } else {
                topWaveIndex = 0
            }
            flights.append(
                TitleFlight(
                    id: topTarget,
                    sourcePiece: nil,
                    title: destinationMeta.title,
                    startFrame: navTitleFrame.offsetBy(dx: -flightOrigin.x, dy: -flightOrigin.y),
                    endFrame: destinationFrame.offsetBy(dx: -flightOrigin.x, dy: -flightOrigin.y),
                    startFontSize: 17,
                    startWeight: .semibold,
                    endFontSize: destinationMeta.fontSize,
                    endWeight: destinationMeta.weight,
                    startOpacity: 1,
                    endOpacity: destinationMeta.opacity,
                    waveIndex: topWaveIndex,
                    waveCount: waveCount
                )
            )
        }

        return flights
    }

    private func bodyHeadingFontSize(for level: Int) -> CGFloat {
        ReaderFont.pointSize(of: HeadingView.textStyle(for: level))
    }

    var body: some View {
        let isNarrationActive = narration?.phase.isActive == true
        let isTitleFlying = isContentsMounted && isTitleFlightActive && !titleFlights.isEmpty
        let hiddenBodyHeadings = isTitleFlying
            ? Set(titleFlights.compactMap(\.sourcePiece))
            : []
        let hiddenContentsTargets = isTitleFlying
            ? Set(titleFlights.map(\.id))
            : []

        let activeNarrationPiece = narration?.phase.activePiece
        let activeNarrationCursor = activeNarrationPiece.flatMap { piece in
            narration?.cursor?.piece == piece ? narration?.cursor : nil
        }
        let activeNarrationSegment = activeNarrationPiece.flatMap { piece in
            narration?.segment(forPiece: piece)
        }

        ReadingSession(
            reader: reader,
            narratedPiece: activeNarrationPiece,
            narrationCursor: activeNarrationCursor,
            narrationSegment: activeNarrationSegment,
            isMeasuringHeadings: isContentsMounted,
            hiddenHeadingPieces: hiddenBodyHeadings,
            onHeadingFrameChange: { piece, frame in
                visibleHeadingFrames[piece] = frame
            }
        )
        .blur(radius: contentsReveal * Self.contentsMaxBlur)
        .opacity(1 - contentsReveal * Self.contentsBackgroundOpacityDrop)
        .allowsHitTesting(!showsContents)
        .overlay {
            if isContentsMounted {
                ContentsOverlay(
                    reader: reader,
                    isPresented: showsContents,
                    revealProgress: contentsReveal,
                    hiddenTargets: hiddenContentsTargets,
                    onTargetGeometryChange: { target, title, frame, fontSize, weight, opacity in
                        guard contentsPhase != .closing else {
                            return
                        }
                        contentsHeadingFrames[target] = frame
                        contentsHeadingMeta[target] = ContentsTitleMeta(
                            title: title,
                            fontSize: fontSize,
                            weight: weight,
                            opacity: opacity
                        )
                        if contentsPhase == .preparing, target == navTitleTarget {
                            _ = startContentsOpenIfReady()
                        }
                    },
                    onFollowComplete: {
                        guard contentsPhase == .preparing else {
                            return
                        }
                        hasSettledContentsScroll = true
                        _ = startContentsOpenIfReady()
                    },
                    onOpenReady: beginContentsOpen,
                    onSelectHeading: dismissAndJump,
                    dismiss: { setContentsVisible(false) }
                )
                .allowsHitTesting(showsContents)
            }
        }
        .overlay(alignment: .topLeading) {
            if isContentsMounted {
                Color.clear
                    .onGeometryChange(for: CGPoint.self) { proxy in
                        proxy.frame(in: .global).origin
                    } action: { origin in
                        flightOrigin = origin
                    }
                    .overlay(alignment: .topLeading) {
                        if isTitleFlying {
                            ZStack(alignment: .topLeading) {
                                ForEach(titleFlights) { flight in
                                    let resolvedEndFrame = contentsHeadingFrames[flight.id]
                                        .map { $0.offsetBy(dx: -flightOrigin.x, dy: -flightOrigin.y) }
                                        ?? flight.endFrame
                                    ContentsTitleFlight(
                                        title: flight.title,
                                        startFrame: flight.startFrame,
                                        endFrame: resolvedEndFrame,
                                        startFontSize: flight.startFontSize,
                                        startWeight: flight.startWeight,
                                        startReaderFont: flight.sourcePiece != nil ? readerFont : .system,
                                        endFontSize: flight.endFontSize,
                                        endWeight: flight.endWeight,
                                        startOpacity: flight.startOpacity,
                                        endOpacity: flight.endOpacity,
                                        waveIndex: flight.waveIndex,
                                        waveCount: flight.waveCount,
                                        progress: contentsReveal
                                    )
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }
        }
            .safeAreaBar(edge: .top, spacing: 0) {
                if reader.state.find != nil {
                    FindBar(reader: reader)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if let narration, narration.phase.isActive {
                    AudioNarrationBar(player: narration)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.22), value: reader.state.find != nil)
            .animation(.smooth(duration: 0.24), value: isNarrationActive)
            .modifier(ReaderAppearanceModifier())
            .navigationBarTitleDisplayMode(.inline)
            #if targetEnvironment(macCatalyst)
            .navigationTitle(currentHeadingTitle)
            .toolbarTitleMenu {
                if !reader.document.headings.isEmpty {
                    contentsMenuItems
                }
            }
            #endif
            .toolbar {
                #if !targetEnvironment(macCatalyst)
                ToolbarItem(placement: .principal) {
                    SectionTitle(
                        reader: reader,
                        showsContents: showsContents,
                        isContentsMounted: isContentsMounted,
                        onTitleFrameChange: { _, frame in
                            navTitleFrame = frame
                        },
                        toggleContents: { setContentsVisible(!showsContents) }
                    )
                }
                #endif

                ToolbarItem(placement: .topBarTrailing) {
                    ReaderMenu(
                        reader: reader,
                        page: sourceURL,
                        isListening: isNarrationActive,
                        onListen: toggleNarration
                    )
                }
            }
            .fullScreenCover(
                isPresented: Binding(
                    get: { reader.state.speedStart != nil },
                    set: { isPresented in
                        if !isPresented {
                            reader.send(.speedReading(false))
                        }
                    }
                )
            ) {
                if let speedStart = reader.state.speedStart {
                    SpeedReader(reader: reader, start: speedStart)
                        .environment(library)
                }
            }
            .onChange(of: isNarrationActive) { _, active in
                reader.setNarrationActive(active)
                if !active {
                    reader.onNarrationSeek = nil
                }
            }
            .onDisappear {
                reader.setNarrationActive(false)
                reader.onNarrationSeek = nil
                narration?.stop()
                Task {
                    await library.saveProgress()
                }
            }
    }

    private func setContentsVisible(_ visible: Bool) {
        if visible {
            switch contentsPhase {
            case .closed:
                contentsFallbackTask?.cancel()
                contentsFallbackTask = nil
                contentsAnimationTask?.cancel()
                contentsAnimationTask = nil
                contentsReveal = 0
                isTitleFlightActive = false
                titleFlights = []
                hasSettledContentsScroll = reader.activeHeading == nil
                contentsPhase = .preparing
            case .closing:
                contentsFallbackTask?.cancel()
                contentsFallbackTask = nil
                animateContents(to: true)
            case .preparing, .open:
                break
            }
        } else {
            guard contentsPhase == .open || contentsPhase == .preparing else {
                return
            }
            contentsFallbackTask?.cancel()
            contentsFallbackTask = nil
            animateContents(to: false)
        }
    }

    private func dismissAndJump(to headingPiece: Int) {
        contentsTransitionID &+= 1
        let transitionID = contentsTransitionID
        contentsFallbackTask?.cancel()
        contentsFallbackTask = nil
        contentsAnimationTask?.cancel()
        contentsAnimationTask = nil
        isTitleFlightActive = false
        titleFlights = []
        contentsPhase = .closing
        reader.send(.jumpToHeading(headingPiece))
        withAnimation(Self.contentsCloseAnimation, completionCriteria: .removed) {
            contentsReveal = 0
        } completion: {
            if transitionID == contentsTransitionID, contentsPhase == .closing {
                resetContentsState()
            }
        }
    }

    private func beginContentsOpen() {
        guard contentsPhase == .preparing else {
            return
        }
        if startContentsOpenIfReady() {
            return
        }
        contentsFallbackTask?.cancel()
        contentsFallbackTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, contentsPhase == .preparing else {
                return
            }
            contentsFallbackTask = nil
            launchContentsOpen()
        }
    }

    @discardableResult
    private func startContentsOpenIfReady() -> Bool {
        guard contentsPhase == .preparing, hasSettledContentsScroll else {
            return false
        }
        if navTitleFrame.width > 1 {
            guard let destinationFrame = contentsHeadingFrames[navTitleTarget],
                  destinationFrame.width > 1 else {
                return false
            }
        }
        contentsFallbackTask?.cancel()
        contentsFallbackTask = nil
        launchContentsOpen()
        return true
    }

    private func launchContentsOpen() {
        contentsAnimationTask?.cancel()
        contentsAnimationTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, contentsPhase == .preparing else {
                return
            }
            animateContents(to: true)
        }
    }

    private func animateContents(to targetVisible: Bool) {
        contentsAnimationTask?.cancel()
        contentsTransitionID &+= 1
        let transitionID = contentsTransitionID
        let flights = activeTitleFlights
        titleFlights = flights
        isTitleFlightActive = !flights.isEmpty
        if !targetVisible {
            contentsPhase = .closing
        }
        DispatchQueue.main.async {
            guard transitionID == contentsTransitionID else {
                return
            }
            contentsAnimationTask = nil
            let targetProgress: CGFloat = targetVisible ? 1 : 0
            if targetVisible {
                contentsPhase = .open
            }
            withAnimation(Self.contentsAnimation, completionCriteria: .removed) {
                contentsReveal = targetProgress
            } completion: {
                guard transitionID == contentsTransitionID else {
                    return
                }
                if targetVisible {
                    isTitleFlightActive = false
                    titleFlights = []
                } else {
                    resetContentsState()
                }
            }
        }
    }

    private func resetContentsState() {
        isTitleFlightActive = false
        titleFlights = []
        contentsPhase = .closed
        hasSettledContentsScroll = false
        visibleHeadingFrames = [:]
        contentsHeadingFrames = [:]
        contentsHeadingMeta = [:]
    }

    private func toggleNarration() {
        if let existing = narration, existing.phase.isActive {
            existing.stop()
            reader.setNarrationActive(false)
            reader.onNarrationSeek = nil
            return
        }

        let player: AudioNarrationPlayer
        if let existing = narration {
            player = existing
        } else {
            let created = AudioNarrationPlayer(server: server)
            narration = created
            player = created
        }

        reader.setNarrationActive(true)
        reader.onNarrationSeek = { [weak player] piece, fraction in
            player?.seek(toPiece: piece, fraction: fraction, resumeIfPaused: true)
        }
        player.onCursorChanged = { cursor in
            reader.send(.narratedCursor(cursor))
        }
        player.onActivePieceChanged = nil

        let baseURL = reader.baseURL
        let blocks = AudioNarrationPlayer.narrationBlocks(from: reader.document) { markdown in
            MarkedMarkdown.plainText(markdown, baseURL: baseURL)
        }
        let startPiece = reader.state.showsLine ? reader.state.line?.piece : reader.state.place
        player.start(
            itemID: reader.materialID,
            title: reader.title,
            blocks: blocks,
            startPiece: startPiece
        )
    }

    private var currentHeadingTitle: String {
        if let passedHeading = reader.passedHeading {
            return reader.headingTitle(at: passedHeading.index)
                ?? MarkedMarkdown.plainText(passedHeading.title, baseURL: nil)
        }
        return reader.title
    }

    @ViewBuilder
    private var contentsMenuItems: some View {
        let activeHeadingPiece = reader.activeHeading
        let baseLevel = reader.document.headings.map(\.level).min() ?? 1

        ForEach(reader.document.headings) { heading in
            let indent = String(repeating: "   ", count: max(heading.level - baseLevel, 0))
            let headingTitle = reader.headingTitle(at: heading.piece)
                ?? MarkedMarkdown.plainText(heading.title, baseURL: nil)

            Button {
                reader.send(.jumpToHeading(heading.piece))
            } label: {
                if heading.piece == activeHeadingPiece {
                    Label(indent + headingTitle, systemImage: "checkmark")
                } else {
                    Text(indent + headingTitle)
                }
            }
        }
    }
}

private enum ContentsPhase: Equatable {
    case closed
    case preparing
    case open
    case closing
}

private enum ContentsTitleTarget: Hashable {
    case articleTitle
    case heading(Int)
}

private struct ContentsTitleMeta {
    let title: String
    let fontSize: CGFloat
    let weight: Font.Weight
    let opacity: Double
}

private struct TitleFlight: Identifiable {
    let id: ContentsTitleTarget
    let sourcePiece: Int?
    let title: String
    let startFrame: CGRect
    let endFrame: CGRect
    let startFontSize: CGFloat
    let startWeight: Font.Weight
    let endFontSize: CGFloat
    let endWeight: Font.Weight
    let startOpacity: Double
    let endOpacity: Double
    let waveIndex: Int
    let waveCount: Int
}

private struct SectionTitle: View {
    let reader: ReaderCoordinator
    let showsContents: Bool
    let isContentsMounted: Bool
    let onTitleFrameChange: (String, CGRect) -> Void
    let toggleContents: () -> Void

    private static let ghostTitleOpacity = 0.28
    private static let ghostChevronOpacity = 0.65

    private var passedHeading: (index: Int, title: String)? {
        reader.passedHeading
    }

    private var titleTarget: ContentsTitleTarget {
        if let passedHeading {
            return .heading(passedHeading.index)
        }
        return .articleTitle
    }

    private var headingLabel: String {
        if let passedHeading {
            return reader.headingTitle(at: passedHeading.index)
                ?? MarkedMarkdown.plainText(passedHeading.title, baseURL: nil)
        }
        return reader.title
    }

    var body: some View {
        if reader.document.headings.isEmpty {
            plainTitle
        } else {
            Button(action: toggleContents) {
                HStack(spacing: 5) {
                    Text(headingLabel)
                        .font(.headline)
                        .lineLimit(1)
                        .opacity(isContentsMounted ? Self.ghostTitleOpacity : 1)
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .global)
                        } action: { frame in
                            onTitleFrameChange(headingLabel, frame)
                        }

                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary.opacity(showsContents ? Self.ghostChevronOpacity : 1))
                        .rotationEffect(.degrees(showsContents ? 180 : 0))
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .animation(.spring(duration: 0.24, bounce: 0.06), value: showsContents)
        }
    }

    private var plainTitle: some View {
        ZStack(alignment: .leading) {
            if let passedHeading {
                let headingTitle = reader.headingTitle(at: passedHeading.index)
                    ?? MarkedMarkdown.plainText(passedHeading.title, baseURL: nil)
                Text(headingTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .id(passedHeading.index)
                    .transition(.blurReplace)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.smooth(duration: 0.35), value: passedHeading?.index)
    }
}

private struct ContentsOverlay: View {
    @Environment(LibraryModel.self) private var library
    let reader: ReaderCoordinator
    let isPresented: Bool
    let revealProgress: CGFloat
    let hiddenTargets: Set<ContentsTitleTarget>
    let onTargetGeometryChange: (ContentsTitleTarget, String, CGRect, CGFloat, Font.Weight, Double) -> Void
    let onFollowComplete: () -> Void
    let onOpenReady: () -> Void
    let onSelectHeading: (Int) -> Void
    let dismiss: () -> Void

    fileprivate static let maxWaveSteps = 10
    fileprivate static let leadRowsBeforeActive = 5
    private static let headingIndentStep: CGFloat = 20

    private var minimumHeadingLevel: Int {
        reader.document.headings.map(\.level).min() ?? 1
    }

    private func pieceIndices(from startPiece: Int, upTo endPiece: Int) -> [Int] {
        guard startPiece < endPiece else {
            return []
        }
        return (startPiece ..< endPiece).filter { pieceIndex in
            guard reader.document.blocks.indices.contains(pieceIndex) else {
                return false
            }
            if case .heading = reader.document.blocks[pieceIndex] {
                return false
            }
            return true
        }
    }

    private func readShare(
        of pieceIndex: Int,
        activeReadingLine: ReadingLine?,
        currentPieceIndex: Int?
    ) -> Double {
        if let activeReadingLine {
            return library.progress.readShare(of: pieceIndex, in: reader.materialID, line: activeReadingLine)
        }
        return library.progress.isPieceRead(pieceIndex, of: reader.materialID, current: currentPieceIndex) ? 1 : 0
    }

    private func isSectionRead(
        shares: [Double],
        headingPiece: Int,
        activeHeadingPiece: Int?
    ) -> Bool {
        if !shares.isEmpty {
            return shares.contains { $0 >= 1 }
        }
        return activeHeadingPiece.map { headingPiece < $0 } ?? false
    }

    var body: some View {
        let headings = reader.document.headings
        let headingPositions = Dictionary(
            uniqueKeysWithValues: headings.enumerated().map { index, heading in
                (heading.piece, index)
            }
        )
        let activeHeadingPiece = reader.activeHeading
        let activeListIndex = activeHeadingPiece.flatMap { headingPositions[$0] }
        let waveStartIndex = activeListIndex.map { max($0 - Self.leadRowsBeforeActive, 0) } ?? 0
        let totalRowCount = headings.count + 1
        let waveCount = min(max(totalRowCount - waveStartIndex, 1), Self.maxWaveSteps)
        let baseLevel = minimumHeadingLevel
        let activeReadingLine = reader.state.showsLine ? reader.state.line : nil
        let currentPieceIndex = reader.current(in: reader.visible)
        let introEndPiece = headings.first?.piece ?? reader.document.blocks.count
        let introPieces = pieceIndices(from: 0, upTo: introEndPiece)
        let introShares = introPieces.map { pieceIndex in
            readShare(
                of: pieceIndex,
                activeReadingLine: activeReadingLine,
                currentPieceIndex: currentPieceIndex
            )
        }

        ZStack {
            Color.clear
                .contentShape(.rect)
                .ignoresSafeArea()
                .onTapGesture(perform: dismiss)

            PlateScrollList(
                items: headings,
                id: \.id,
                spacing: REEDSpacing.xxs,
                horizontalPadding: 0,
                topPadding: REEDSpacing.sm,
                bottomPadding: REEDSpacing.section,
                maxContentWidth: REEDMetrics.listMaxWidth,
                followID: activeHeadingPiece,
                followAnchor: .center,
                followAnimates: false,
                onFollowComplete: onFollowComplete,
                disablesScrollToTop: true
            ) {
                articleTitleHeader(
                    isMatched: hiddenTargets.contains(.articleTitle),
                    introShares: introShares,
                    activeHeadingPiece: activeHeadingPiece,
                    waveCount: waveCount
                )
            } row: { heading in
                let headingIndex = headingPositions[heading.piece] ?? 0
                let rowIndex = headingIndex + 1
                let waveIndex = max(rowIndex - waveStartIndex, 0)
                let depth = max(heading.level - baseLevel, 0)
                let indent = CGFloat(depth) * Self.headingIndentStep
                let headingTitle = reader.headingTitle(at: heading.piece)
                    ?? MarkedMarkdown.plainText(heading.title, baseURL: nil)
                let nextHeadingPiece = headingIndex + 1 < headings.count
                    ? headings[headingIndex + 1].piece
                    : reader.document.blocks.count
                let sectionShares = pieceIndices(from: heading.piece + 1, upTo: nextHeadingPiece).map { pieceIndex in
                    readShare(
                        of: pieceIndex,
                        activeReadingLine: activeReadingLine,
                        currentPieceIndex: currentPieceIndex
                    )
                }
                let isRead = isSectionRead(
                    shares: sectionShares,
                    headingPiece: heading.piece,
                    activeHeadingPiece: activeHeadingPiece
                )
                let rowTarget = ContentsTitleTarget.heading(heading.piece)
                let isMatched = hiddenTargets.contains(rowTarget)

                VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                    Button {
                        onSelectHeading(heading.piece)
                    } label: {
                        matchedTitleText(
                            headingTitle,
                            target: rowTarget,
                            isMatched: isMatched,
                            fontSize: headingFontSize(for: depth),
                            weight: headingFontWeight(for: depth),
                            opacity: isRead ? REEDColor.readOpacity : 1
                        )
                        .font(headingFont(for: depth))
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .opacity(isRead ? REEDColor.readOpacity : 1)
                        .contentShape(.rect)
                        .modifier(
                            ContentsRevealRow(
                                progress: revealProgress,
                                waveIndex: waveIndex,
                                waveCount: waveCount,
                                isPinned: isMatched
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, REEDSpacing.gutter + indent)
                    .padding(.trailing, REEDSpacing.gutter)

                    if !sectionShares.isEmpty {
                        ContentsChapterBars(shares: sectionShares)
                            .padding(.leading, REEDSpacing.gutter + indent)
                            .padding(.trailing, REEDSpacing.gutter)
                            .modifier(
                                ContentsRevealRow(
                                    progress: revealProgress,
                                    waveIndex: waveIndex,
                                    waveCount: waveCount,
                                    isPinned: false
                                )
                            )
                    }
                }
                .padding(.vertical, depth == 0 ? REEDSpacing.sm : REEDSpacing.xs)
            } footer: {
                EmptyView()
            } contentOverlay: {
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear(perform: onOpenReady)
    }

    private func articleTitleHeader(
        isMatched: Bool,
        introShares: [Double],
        activeHeadingPiece: Int?,
        waveCount: Int
    ) -> some View {
        let isRead = isSectionRead(
            shares: introShares,
            headingPiece: 0,
            activeHeadingPiece: activeHeadingPiece
        )

        return VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            Button(action: dismiss) {
                matchedTitleText(
                    reader.title,
                    target: .articleTitle,
                    isMatched: isMatched,
                    fontSize: 28,
                    weight: .bold,
                    opacity: isRead ? REEDColor.readOpacity : 1
                )
                .font(REEDTypography.sectionTitle)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(isRead ? REEDColor.readOpacity : 1)
                .contentShape(.rect)
                .modifier(
                    ContentsRevealRow(
                        progress: revealProgress,
                        waveIndex: 0,
                        waveCount: waveCount,
                        isPinned: isMatched
                    )
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, REEDSpacing.gutter)

            if !introShares.isEmpty {
                ContentsChapterBars(shares: introShares)
                    .padding(.horizontal, REEDSpacing.gutter)
                    .modifier(
                        ContentsRevealRow(
                            progress: revealProgress,
                            waveIndex: 0,
                            waveCount: waveCount,
                            isPinned: false
                        )
                    )
            }
        }
        .padding(.top, REEDSpacing.sm)
        .padding(.bottom, REEDSpacing.md)
    }

    @ViewBuilder
    private func matchedTitleText(
        _ title: String,
        target: ContentsTitleTarget,
        isMatched: Bool,
        fontSize: CGFloat,
        weight: Font.Weight,
        opacity: Double
    ) -> some View {
        Text(title)
            .opacity(hiddenTargets.contains(target) ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                onTargetGeometryChange(target, title, frame, fontSize, weight, opacity)
            }
    }

    private func headingFontSize(for depth: Int) -> CGFloat {
        switch depth {
        case 0:
            return 20
        default:
            return 17
        }
    }

    private func headingFontWeight(for depth: Int) -> Font.Weight {
        switch depth {
        case 0:
            return .bold
        case 1:
            return .semibold
        default:
            return .regular
        }
    }

    private func headingFont(for depth: Int) -> Font {
        switch depth {
        case 0:
            return REEDTypography.groupTitle
        case 1:
            return .headline.weight(.semibold)
        default:
            return .body
        }
    }
}

private func contentsWaveProgress(
    progress: CGFloat,
    waveIndex: Int,
    waveCount: Int,
    rowSpan: CGFloat = 0.55
) -> CGFloat {
    let clampedProgress = min(max(progress, 0), 1)
    let maxDelay = max(1 - rowSpan, 0)
    let normalizedIndex: CGFloat
    if waveCount > 1 {
        normalizedIndex = CGFloat(min(max(waveIndex, 0), waveCount - 1)) / CGFloat(waveCount - 1)
    } else {
        normalizedIndex = 0
    }
    let start = normalizedIndex * maxDelay
    return min(max((clampedProgress - start) / rowSpan, 0), 1)
}

private struct ContentsTitleFlight: View, @preconcurrency Animatable {
    let title: String
    let startFrame: CGRect
    let endFrame: CGRect
    let startFontSize: CGFloat
    let startWeight: Font.Weight
    let startReaderFont: ReaderFont
    let endFontSize: CGFloat
    let endWeight: Font.Weight
    let startOpacity: Double
    let endOpacity: Double
    let waveIndex: Int
    let waveCount: Int
    var progress: CGFloat

    private static let maxArcOffset: CGFloat = 22
    private static let midFlightScaleDrop: CGFloat = 0.14
    private static let midFlightOpacityDrop: Double = 0.52

    var animatableData: CGFloat {
        get {
            progress
        }
        set {
            progress = newValue
        }
    }

    var body: some View {
        let local = contentsWaveProgress(
            progress: progress,
            waveIndex: waveIndex,
            waveCount: waveCount
        )
        let arc = sin(local * .pi)
        let deltaX = endFrame.minX - startFrame.minX
        let deltaY = endFrame.minY - startFrame.minY
        let distance = hypot(deltaX, deltaY)
        let arcMagnitude = min(distance * 0.16, Self.maxArcOffset) * arc
        let arcDirection: CGFloat = waveIndex.isMultiple(of: 2) ? 1 : -1
        let curveOffsetX = distance > 1 ? (-deltaY / distance) * arcMagnitude * arcDirection : 0
        let curveOffsetY = distance > 1 ? (deltaX / distance) * arcMagnitude * arcDirection : 0
        let currentX = startFrame.minX + deltaX * local + curveOffsetX
        let currentY = startFrame.minY + deltaY * local + curveOffsetY
        let currentWidth = startFrame.width + (endFrame.width - startFrame.width) * local
        let currentFontSize = startFontSize + (endFontSize - startFontSize) * local
        let baseOpacity = startOpacity + (endOpacity - startOpacity) * Double(local)
        let depthOpacity = baseOpacity * (1 - Self.midFlightOpacityDrop * Double(arc))
        let depthScale = 1 - Self.midFlightScaleDrop * arc
        let weight: Font.Weight = local > 0.5 ? endWeight : startWeight
        let activeFont: ReaderFont = local > 0.5 ? .system : startReaderFont
        let isSingleLineDestination = endFrame.height < endFontSize * 1.8

        Text(title)
            .font(activeFont.font(size: currentFontSize, weight: weight))
            .foregroundStyle(.primary.opacity(depthOpacity))
            .lineLimit(isSingleLineDestination ? 1 : (local > 0.35 ? 3 : 1))
            .multilineTextAlignment(.leading)
            .frame(
                width: max(isSingleLineDestination ? currentWidth + 24 : currentWidth, 1),
                alignment: .topLeading
            )
            .scaleEffect(depthScale, anchor: .topLeading)
            .offset(x: currentX, y: currentY)
    }
}

private struct ContentsChapterBars: View {
    let shares: [Double]

    private static let dotSize: CGFloat = 6
    private static let dotSpacing: CGFloat = 5
    private static let readDotOpacity: Double = 0.18

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Self.dotSpacing) {
                ForEach(Array(shares.enumerated()), id: \.offset) { _, share in
                    chapterDot(share: min(max(share, 0), 1))
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func chapterDot(share: Double) -> some View {
        Circle()
            .fill(Color.primary.opacity(share >= 1 ? Self.readDotOpacity : 1))
            .frame(width: Self.dotSize, height: Self.dotSize)
    }
}

private struct ContentsRevealRow: ViewModifier, @preconcurrency Animatable {
    var progress: CGFloat
    let waveIndex: Int
    let waveCount: Int
    let isPinned: Bool

    private static let rowRevealSpan: CGFloat = 0.55
    private static let maxRevealBlur: CGFloat = 4

    var animatableData: CGFloat {
        get {
            progress
        }
        set {
            progress = newValue
        }
    }

    func body(content: Content) -> some View {
        if isPinned {
            content
        } else {
            let rowProgress = localProgress
            content
                .opacity(rowProgress < 1 ? Double(rowProgress) : 1)
                .blur(radius: rowProgress < 1 ? (1 - rowProgress) * Self.maxRevealBlur : 0)
        }
    }

    private var localProgress: CGFloat {
        contentsWaveProgress(
            progress: progress,
            waveIndex: waveIndex,
            waveCount: waveCount,
            rowSpan: Self.rowRevealSpan
        )
    }
}

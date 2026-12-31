import REEDCore
import SwiftUI
import Textual
import REEDDesignSystem

enum PlateMode: Equatable {
    case reading
    case noting(Int)
}

enum PlateAction {
    case note(Int)
    case done
}

func plateReduce(_ mode: PlateMode, _ action: PlateAction) -> PlateMode {
    switch action {
    case let .note(index): .noting(index)
    case .done: .reading
    }
}

extension AnnotationCommand {
    var title: String {
        switch self {
        case .mark(.highlight): "Highlight"
        case .unmark(.highlight): "Remove Highlight"
        case .mark(.strikethrough): "Strikethrough"
        case .unmark(.strikethrough): "Remove Strikethrough"
        }
    }

    var systemImage: String {
        switch self {
        case .mark(.highlight), .unmark(.highlight): "highlighter"
        case .mark(.strikethrough), .unmark(.strikethrough): "strikethrough"
        }
    }
}

struct NextPullState: Equatable {
    static let showThreshold: CGFloat = 0.1
    static let revealDistance: CGFloat = 24
    static let armThreshold: CGFloat = 72
    static let unarmThreshold: CGFloat = 56

    enum Phase: Equatable {
        case idle
        case pulling(progress: CGFloat)
        case armed
        case triggered
    }

    private(set) var phase: Phase = .idle

    var progress: CGFloat {
        switch phase {
        case .idle:
            0
        case let .pulling(value):
            value
        case .armed, .triggered:
            1
        }
    }

    var isArmed: Bool {
        phase == .armed
    }

    var isVisible: Bool {
        switch phase {
        case .idle, .triggered:
            false
        case .pulling, .armed:
            true
        }
    }

    @discardableResult
    mutating func update(overscroll: CGFloat, isInteracting: Bool) -> Bool {
        let clampedOverscroll = max(overscroll, 0)

        switch phase {
        case .triggered:
            return false

        case .armed:
            if !isInteracting {
                phase = .triggered
                return true
            }
            if clampedOverscroll < Self.unarmThreshold {
                if clampedOverscroll > Self.showThreshold {
                    phase = .pulling(progress: min(clampedOverscroll / Self.armThreshold, 1))
                } else {
                    phase = .idle
                }
            }
            return false

        case .idle, .pulling:
            guard isInteracting else {
                phase = .idle
                return false
            }
            if clampedOverscroll >= Self.armThreshold {
                phase = .armed
            } else if clampedOverscroll > Self.showThreshold {
                phase = .pulling(progress: min(clampedOverscroll / Self.armThreshold, 1))
            } else {
                phase = .idle
            }
            return false
        }
    }

    @discardableResult
    mutating func triggerManually() -> Bool {
        guard phase != .triggered else {
            return false
        }
        phase = .triggered
        return true
    }

    mutating func reset() {
        phase = .idle
    }
}

struct ReadingSession: View {
    @Environment(LibraryModel.self) private var library
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.advanceToNextItem) private var advanceToNextItem
    @Environment(\.preloadNextItem) private var preloadNextItem
    let reader: ReaderCoordinator
    var narratedPiece: Int?
    var narrationCursor: NarrationCursor?
    var narrationSegment: NarrationSegment?
    var upcomingArticle: ReaderCoordinator?
    var smoothResumePiece: Int?
    var onFinishAdvance: (() -> Void)?
    var onAdvanceNext: ((String) -> Void)?
    @State private var containerWidth: CGFloat = 0
    @State private var columnWidth: CGFloat = 0
    @State private var bottomOverscroll: CGFloat = 0
    @State private var isScrollInteracting = false
    @State private var nextPull = NextPullState()
    @State private var isConfirmingComplete = false
    @State private var completingNextItem: LibraryItem?
    @State private var naturalFooterY: CGFloat?
    @State private var lockedUpcomingTopGap: CGFloat?
    @State private var upcomingTopY: CGFloat?
    @State private var isAdvancingScroll = false
    @State private var heldReleaseOffsetY: CGFloat?
    @State private var scrollViewRef: UIScrollView?
    @AppStorage(ReaderAppearance.lineKey) private var showsLine = false
    @AppStorage(ReaderAppearance.tapAdvanceLineKey) private var tapAdvancesLine = false
    @AppStorage(ReaderAppearance.widthKey) private var width = ReaderWidth.comfortable
    @Namespace private var mediaZoom
    @State private var mediaPresenter = MediaPresenter()
    @State private var tapAdvanceDriver = TapAdvanceScrollDriver()
    @State private var offsetLocker = ReleaseOffsetLocker()

    var body: some View {
        let document = reader.document
        let visibleIndices = reader.visible
        let activeReadingLine = reader.state.showsLine ? reader.state.line : nil
        let displayReadingLine = activeReadingLine.map(reader.normalizedLine)
        let currentPieceIndex = reader.current(in: visibleIndices)
        let annotationsByPiece = library.queries.annotations(for: reader.materialID)
        let progress = library.progress
        let markedReadThroughPiece: Int? = if let displayReadingLine {
            displayReadingLine.fraction == 0
                ? visibleIndices.last { $0 < displayReadingLine.piece }
                : displayReadingLine.fraction >= 1 ? displayReadingLine.piece : nil
        } else {
            progress.readThrough[reader.materialID]
        }
        let findMatches = reader.state.find?.matches ?? []
        let findsByPiece = reader.findsByPiece
        let activeFind = reader.state.find?.current.map { findMatches[$0] }
        let returnTarget = reader.returnTarget()
        let canAdvance = progress.status(of: reader.materialID).canMarkReadAndAdvance
        let nextContinueItem = canAdvance
            ? library.queries
                .continueItems(library.progress)
                .first { $0.id != reader.materialID && $0.kind != .link && $0.kind != .hub }
            : nil

        let articleList = PlateScrollList(
            items: visibleIndices,
            id: \.self,
            spacing: 0,
            horizontalPadding: REEDSpacing.gutter,
            topPadding: 0,
            bottomPadding: 80,
            maxContentWidth: containerWidth > 0 ? width.maxContentWidth(in: containerWidth) : nil,
            coordinateSpaceName: Self.column,
            tracksScrollTargets: true,
            tracksTextLines: reader.tracksLineLayout,
            disablesScrollToTop: true,
            onScrollViewReady: { resolvedScrollView in
                scrollViewRef = resolvedScrollView
                offsetLocker.attach(to: resolvedScrollView) { releaseOffsetY in
                    heldReleaseOffsetY = releaseOffsetY
                    isAdvancingScroll = true
                    if nextPull.update(overscroll: max(bottomOverscroll, NextPullState.armThreshold), isInteracting: false) {
                        completeArticle(nextItem: offsetLocker.nextItem, capturedOffsetY: releaseOffsetY)
                    }
                }
                reader.viewportHeight = { [weak resolvedScrollView] in
                    guard let resolvedScrollView else {
                        return 0
                    }
                    return max(
                        resolvedScrollView.bounds.height
                            - resolvedScrollView.adjustedContentInset.top
                            - resolvedScrollView.adjustedContentInset.bottom,
                        0
                    )
                }
                reader.cancelTapAdvanceScroll = { [tapAdvanceDriver] in
                    tapAdvanceDriver.cancel()
                }
                reader.scrollToY = { [weak resolvedScrollView, weak reader, tapAdvanceDriver] targetY, fromLineY, toLineY in
                    guard let resolvedScrollView, let reader else {
                        return
                    }
                    let clampedOffsetY = ReaderCoordinator.clampedContentOffsetY(
                        forTargetY: targetY,
                        contentHeight: resolvedScrollView.contentSize.height,
                        viewportHeight: resolvedScrollView.bounds.height,
                        topInset: resolvedScrollView.adjustedContentInset.top,
                        bottomInset: resolvedScrollView.adjustedContentInset.bottom
                    )
                    tapAdvanceDriver.animate(
                        scrollView: resolvedScrollView,
                        reader: reader,
                        targetOffsetY: clampedOffsetY,
                        fromLineY: fromLineY,
                        toLineY: toLineY,
                        duration: ReaderCoordinator.tapAdvanceDuration
                    )
                }
            },
            onScrollInteract: {
                guard !isAdvancingScroll else {
                    return
                }
                tapAdvanceDriver.cancel()
                reader.noteUserScroll()
            },
            onScrollInteractingChange: { interacting in
                isScrollInteracting = interacting
                offsetLocker.canAdvance = canAdvance
                offsetLocker.hasUpcoming = upcomingArticle != nil
                offsetLocker.nextItem = nextContinueItem
                guard canAdvance else {
                    offsetLocker.isPullArmed = false
                    return
                }
                if nextPull.update(overscroll: bottomOverscroll, isInteracting: interacting) {
                    completeArticle(nextItem: nextContinueItem)
                }
                offsetLocker.isPullArmed = nextPull.isArmed
            },
            onBottomOverscrollChange: { overscroll in
                bottomOverscroll = overscroll
                offsetLocker.canAdvance = canAdvance
                offsetLocker.hasUpcoming = upcomingArticle != nil
                offsetLocker.nextItem = nextContinueItem
                guard canAdvance else {
                    offsetLocker.isPullArmed = false
                    return
                }
                if nextPull.update(overscroll: overscroll, isInteracting: isScrollInteracting) {
                    completeArticle(nextItem: nextContinueItem)
                }
                offsetLocker.isPullArmed = nextPull.isArmed
            },
            onVisibleIDsChange: { visiblePieceIndices in
                reader.shownChanged(visiblePieceIndices)
                if let topPieceIndex = visiblePieceIndices.min() {
                    reader.send(.scrolled(topPieceIndex))
                }
            },
            onContentWidthChange: { width in
                columnWidth = width
            },
            onTextLinesChange: { lines in
                reader.textLinesChanged(lines)
            },
            onProxyReady: { proxy in
                reader.scroll = { proxy.scrollTo($0, anchor: $1) }
            }
        ) {
            articleHeader(document: document)
        } row: { pieceIndex in
            let readShare = displayReadingLine.map {
                progress.readShare(of: pieceIndex, in: reader.materialID, line: $0)
            } ?? (progress.isPieceRead(pieceIndex, of: reader.materialID, current: currentPieceIndex) ? 1 : 0)

            articleRow(
                pieceIndex: pieceIndex,
                document: document,
                readShare: readShare,
                markedReadThroughPiece: markedReadThroughPiece,
                annotationsByPiece: annotationsByPiece,
                findsByPiece: findsByPiece,
                activeFind: activeFind
            )
        } footer: {
            Color.clear
                .frame(height: 0)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .named(Self.column)).minY
                } action: { minY in
                    if upcomingArticle == nil {
                        naturalFooterY = minY
                    }
                }
            if let nextReader = upcomingArticle {
                let topGap = lockedUpcomingTopGap ?? computedUpcomingTopGap()
                upcomingArticleSection(for: nextReader, topGap: topGap)
            }
        } contentOverlay: {
            if activeReadingLine != nil {
                ReadingLineView(reader: reader)
                TapAdvanceInstaller(
                    isEnabled: tapAdvancesLine && reader.state.mode == .reading,
                    reader: reader,
                    mediaPresenter: mediaPresenter
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
        }

        articleList
        .allowsHitTesting(!isAdvancingScroll)
        .overlay(alignment: .bottom) {
            nextArticleBubble(
                canAdvance: canAdvance,
                nextItem: isConfirmingComplete || upcomingArticle != nil ? completingNextItem : nextContinueItem
            )
        }
        .task(id: nextContinueItem?.id) {
            if canAdvance, let nextID = nextContinueItem?.id {
                preloadNextItem?(nextID)
            }
        }
        .task(id: smoothResumePiece) {
            guard let resumePiece = smoothResumePiece,
                  resumePiece > 0,
                  let targetPiece = readingPlaceTarget(place: resumePiece, visible: reader.visible) else {
                return
            }
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else {
                return
            }
            withAnimation(REEDMotion.pagePush) {
                reader.scroll(targetPiece, REEDMetrics.readingAnchor)
            }
        }
        .task(id: upcomingArticle.map { ObjectIdentifier($0) }) {
            guard upcomingArticle != nil else {
                if !offsetLocker.isLocked {
                    isAdvancingScroll = false
                }
                lockedUpcomingTopGap = nil
                upcomingTopY = nil
                return
            }
            isAdvancingScroll = true
            let frozenOffsetY = offsetLocker.lockedOffsetY ?? heldReleaseOffsetY ?? scrollViewRef?.contentOffset.y
            if lockedUpcomingTopGap == nil {
                lockedUpcomingTopGap = computedUpcomingTopGap(frozenOffsetY: frozenOffsetY)
            }
            if let scrollView = scrollViewRef, let frozenOffsetY {
                offsetLocker.lock(scrollView: scrollView, at: frozenOffsetY)
            }
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["REED_UI_QA_ROUTE"] == "reader-next",
               let scrollView = scrollViewRef {
                offsetLocker.unlock()
                let bottomY = max(scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom, -scrollView.adjustedContentInset.top)
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: bottomY), animated: false)
                lockedUpcomingTopGap = computedUpcomingTopGap(frozenOffsetY: bottomY)
                offsetLocker.lock(scrollView: scrollView, at: bottomY)
            }
            #endif
            for _ in 0 ..< 14 {
                await Task.yield()
                if upcomingTopY != nil {
                    break
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard !Task.isCancelled, let scrollView = scrollViewRef, let anchorY = upcomingTopY else {
                offsetLocker.unlock()
                heldReleaseOffsetY = nil
                isAdvancingScroll = false
                isConfirmingComplete = false
                completingNextItem = nil
                onFinishAdvance?()
                return
            }
            let targetOffsetY = max(
                anchorY - scrollView.adjustedContentInset.top,
                scrollView.contentOffset.y
            )
            offsetLocker.unlock()
            heldReleaseOffsetY = nil
            tapAdvanceDriver.animate(
                scrollView: scrollView,
                reader: reader,
                targetOffsetY: targetOffsetY,
                fromLineY: nil,
                toLineY: nil,
                duration: REEDMotion.pagePushDuration,
                easeInOut: true
            ) {
                isAdvancingScroll = false
                isConfirmingComplete = false
                completingNextItem = nil
                onFinishAdvance?()
            }
        }
        .onAppear {
            offsetLocker.unlock()
            offsetLocker.isPullArmed = false
            offsetLocker.canAdvance = canAdvance
            offsetLocker.hasUpcoming = upcomingArticle != nil
            offsetLocker.nextItem = nextContinueItem
            nextPull.reset()
            isConfirmingComplete = false
            completingNextItem = nil
            isScrollInteracting = false
            heldReleaseOffsetY = nil
            lockedUpcomingTopGap = nil
            isAdvancingScroll = false
        }
        .onChange(of: canAdvance, initial: true) { _, value in
            offsetLocker.canAdvance = value
        }
        .onChange(of: upcomingArticle != nil, initial: true) { _, value in
            offsetLocker.hasUpcoming = value
        }
        .onChange(of: nextContinueItem?.id, initial: true) { _, _ in
            offsetLocker.nextItem = nextContinueItem
        }
        .onChange(of: reader.materialID) {
            offsetLocker.unlock()
            offsetLocker.isPullArmed = false
            heldReleaseOffsetY = nil
            lockedUpcomingTopGap = nil
            isAdvancingScroll = false
            nextPull.reset()
            isConfirmingComplete = false
            completingNextItem = nil
            bottomOverscroll = 0
            isScrollInteracting = false
        }
        .onDisappear {
            offsetLocker.detach()
            heldReleaseOffsetY = nil
            lockedUpcomingTopGap = nil
            tapAdvanceDriver.cancel()
            reader.cancelTapAdvanceScroll = nil
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: nextPull.isArmed) { _, armed in
            armed
        }
        .overlay(alignment: .bottomTrailing) {
            returnToReadingButton(returnTarget)
        }
        .animation(.snappy(duration: 0.22), value: returnTarget)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            containerWidth = $0
        }
        .onChange(of: showsLine) {
            reader.send(.showLine(showsLine))
        }
        .animation(.easeOut(duration: 0.3)) {
            $0.opacity(reader.state.hidesColumn ? 0 : 1)
        }
        .task(id: ObjectIdentifier(reader)) {
            await Task.yield()
            reader.send(.opened)
        }
        .environment(reader)
        .presentsMedia(mediaPresenter)
        .environment(\.mediaZoom, mediaZoom)
        .environment(\.mediaPresenter, mediaPresenter)
        .environment(\.plateTextWidth, columnWidth > 0 ? columnWidth - 2 * REEDMetrics.cardPadding : nil)
        .environment(\.openURL, OpenURLAction { destinationURL in
            reader.suppressTapAdvance()
            guard destinationURL.isFileURL, ImageFiles.headerSize(of: destinationURL) != nil else {
                return .systemAction
            }
            mediaPresenter.open(destinationURL)
            return .handled
        })
        .toolbar {
            if reader.state.mode != .reading {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        reader.send(.plate(.done))
                    }
                }
            }
        }
    }

    nonisolated static let column = "column"

    @ViewBuilder
    private func articleHeader(document: ReaderDocument) -> some View {
        if let leadIndex = document.lead,
           case let .image(_, imagePath) = document.blocks[leadIndex] {
            let coverImageURL = reader.baseURL.appending(path: imagePath)
            LeadImage(url: coverImageURL)
                .opensMedia(coverImageURL)
                .padding(.bottom, REEDSpacing.gap)
        }

        MaterialHeader(title: reader.title, source: reader.source)
            .padding(.bottom, 2 * REEDSpacing.gap)
    }

    private func computedUpcomingTopGap(frozenOffsetY: CGFloat? = nil) -> CGFloat {
        guard let scrollView = scrollViewRef else {
            return REEDMetrics.pagePushGap
        }
        let currentOffsetY = frozenOffsetY ?? offsetLocker.lockedOffsetY ?? heldReleaseOffsetY ?? scrollView.contentOffset.y
        let viewportBottomInColumn = currentOffsetY + scrollView.bounds.height
        let baseY = naturalFooterY ?? max(scrollView.contentSize.height - 80, 0)
        let offscreenGap = viewportBottomInColumn - baseY + REEDSpacing.gap
        return max(REEDMetrics.pagePushGap, offscreenGap)
    }

    @ViewBuilder
    private func upcomingArticleSection(for nextReader: ReaderCoordinator, topGap: CGFloat) -> some View {
        let previewIndices = Array(nextReader.visible.prefix(10))
        let minSectionHeight = max(scrollViewRef?.bounds.height ?? 900, 900)

        VStack(alignment: .leading, spacing: 0) {
            if let leadIndex = nextReader.document.lead,
               case let .image(_, imagePath) = nextReader.document.blocks[leadIndex] {
                LeadImage(url: nextReader.baseURL.appending(path: imagePath))
                    .padding(.bottom, REEDSpacing.gap)
            }

            MaterialHeader(title: nextReader.title, source: nextReader.source)
                .padding(.bottom, 2 * REEDSpacing.gap)

            ForEach(previewIndices, id: \.self) { pieceIndex in
                BlockView(
                    block: nextReader.document.blocks[pieceIndex],
                    index: pieceIndex,
                    baseURL: nextReader.baseURL,
                    isNoting: false,
                    readShare: 0,
                    markedReadThrough: false,
                    annotations: [],
                    fold: fold(of: pieceIndex, in: nextReader.document, folded: nextReader.state.folded),
                    finds: [],
                    activeFind: nil,
                    narration: .none,
                    allowsNarrationTap: false
                )
                .equatable()
                .padding(.bottom, REEDSpacing.gap)
            }
        }
        .environment(nextReader)
        .frame(maxWidth: .infinity, minHeight: minSectionHeight, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(Self.column)).minY
        } action: { minY in
            if minY > 0 {
                upcomingTopY = minY
            }
        }
        .padding(.top, topGap)
    }

    private func articleRow(
        pieceIndex: Int,
        document: ReaderDocument,
        readShare: Double,
        markedReadThroughPiece: Int?,
        annotationsByPiece: [Int: [Annotation]],
        findsByPiece: [Int: [TextSpan]],
        activeFind: TextMatch?
    ) -> some View {
        BlockView(
            block: document.blocks[pieceIndex],
            index: pieceIndex,
            baseURL: reader.baseURL,
            isNoting: reader.state.mode == .noting(pieceIndex),
            readShare: readShare,
            markedReadThrough: markedReadThroughPiece == pieceIndex,
            annotations: annotationsByPiece[pieceIndex] ?? [],
            fold: fold(of: pieceIndex, in: document),
            finds: findsByPiece[pieceIndex] ?? [],
            activeFind: activeFind?.piece == pieceIndex ? activeFind?.span : nil,
            narration: narrationAppearance(for: pieceIndex),
            allowsNarrationTap: narratedPiece != nil && !tapAdvancesLine
        )
        .equatable()
        .padding(.bottom, REEDSpacing.gap)
        .reedRowFrame(active: reader.tracksLineLayout, in: Self.column) { frame in
            reader.rowChanged(pieceIndex, frame)
        }
        .modifier(Reveal(isNew: reader.revealed.contains(pieceIndex)))
    }

    private func narrationAppearance(for pieceIndex: Int) -> NarrationBlockAppearance {
        guard let narratedPiece else {
            return .none
        }
        if pieceIndex < narratedPiece {
            return .spoken
        }
        if pieceIndex == narratedPiece {
            return .active(cursor: narrationCursor, segment: narrationSegment)
        }
        return .upcoming
    }

    @ViewBuilder
    private func returnToReadingButton(_ returnTarget: ReturnTarget?) -> some View {
        if let returnTarget {
            Button {
                if reader.isNarrationActive, reader.narrationScrollMode == .detached {
                    reader.resumeNarrationAutoScroll()
                } else if reader.state.showsLine,
                          let activeLine = reader.state.line,
                          reader.y(of: activeLine) != nil {
                    reader.scrollToReadingLine(activeLine)
                } else {
                    withAnimation(.smooth(duration: 0.3)) {
                        reader.scroll(returnTarget.piece, REEDMetrics.readingAnchor)
                    }
                }
            } label: {
                Image(
                    systemName: returnTarget.direction == .up
                        ? "chevron.up"
                        : "chevron.down"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .glassEffect(.regular, in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Return to Reading Place")
            .padding(.trailing, REEDSpacing.gutter)
            .padding(.bottom, REEDSpacing.gutter)
            .transition(.scale(scale: 0.85).combined(with: .opacity))
        }
    }

    private func fold(of index: Int, in document: ReaderDocument) -> HeadingFold {
        fold(of: index, in: document, folded: reader.state.folded)
    }

    private func fold(of index: Int, in document: ReaderDocument, folded: Set<Int>) -> HeadingFold {
        guard document.holdsBlocks(index), let section = document.sections[index] else {
            return .none
        }
        return folded.contains(index) ? .closed(hidden: section.size) : .open
    }

    @ViewBuilder
    private func nextArticleBubble(canAdvance: Bool, nextItem: LibraryItem?) -> some View {
        let isAdvancing = upcomingArticle != nil
        let isShown = (isConfirmingComplete || (canAdvance && bottomOverscroll > NextPullState.showThreshold)) && !isAdvancing
        let activePull = isConfirmingComplete ? max(bottomOverscroll, NextPullState.armThreshold) : bottomOverscroll
        let reveal = isConfirmingComplete ? 1 : min(max(activePull / NextPullState.revealDistance, 0), 1)
        let armProgress = isConfirmingComplete ? 1 : min(max(activePull / NextPullState.armThreshold, 0), 1)
        let isArmed = nextPull.isArmed || isConfirmingComplete
        let travelPull = max(activePull - NextPullState.revealDistance, 0)
        let riseOffset = shouldRiseOffset(isShown: isShown, isAdvancing: isAdvancing, reveal: reveal, extraPull: travelPull)
        let pillOpacity = isShown ? Double(min(reveal * 2.2, 1)) : 0

        Button {
            if nextPull.triggerManually() {
                completeArticle(nextItem: nextItem)
            }
        } label: {
            HStack(spacing: REEDSpacing.sm) {
                Image(systemName: isArmed ? "checkmark.circle.fill" : "arrow.up.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isArmed ? REEDColor.onAccent : .primary)
                    .contentTransition(.symbolEffect(.replace.downUp))
                    .symbolEffect(.bounce.up, value: isArmed)
                Text(nextItem == nil ? "Mark Read" : "Mark Read & Next")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isArmed ? REEDColor.onAccent : .primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background {
                Capsule()
                    .fill(REEDColor.accent)
                    .opacity(isArmed ? 1 : 0)
            }
            .glassEffect(
                isArmed ? .regular.tint(REEDColor.accent) : .regular,
                in: .capsule
            )
            .animation(REEDMotion.snappy, value: isArmed)
        }
        .buttonStyle(.plain)
        .scaleEffect(isConfirmingComplete ? 1.06 : (0.94 + 0.06 * armProgress + (isArmed ? 0.04 : 0)))
        .opacity(pillOpacity)
        .offset(y: riseOffset)
        .padding(.bottom, REEDSpacing.gutter)
        .allowsHitTesting(isShown)
        .animation(REEDMotion.snappy, value: isConfirmingComplete)
        .animation(REEDMotion.smooth, value: isAdvancing)
    }

    private func shouldRiseOffset(isShown: Bool, isAdvancing: Bool, reveal: CGFloat, extraPull: CGFloat) -> CGFloat {
        if isAdvancing {
            return 28
        }
        if !isShown {
            return 76
        }
        return (1 - reveal) * 68 - extraPull * 0.25
    }

    private func completeArticle(nextItem: LibraryItem?, capturedOffsetY: CGFloat? = nil) {
        isConfirmingComplete = true
        completingNextItem = nextItem
        offsetLocker.isPullArmed = false
        if nextItem != nil, let scrollView = scrollViewRef {
            let releaseOffsetY = capturedOffsetY ?? offsetLocker.lockedOffsetY ?? scrollView.contentOffset.y
            heldReleaseOffsetY = releaseOffsetY
            isAdvancingScroll = true
            offsetLocker.lock(scrollView: scrollView, at: releaseOffsetY)
        }
        let itemID = reader.materialID

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(REEDMotion.markReadConfirmHold))
            library.apply(.setRead(true, itemID: itemID))
            Task {
                await library.saveProgress()
            }
            if nextItem == nil {
                isConfirmingComplete = false
                completingNextItem = nil
            }
            performArticleAdvance(nextItem: nextItem)
        }
    }

    private func performArticleAdvance(nextItem: LibraryItem?) {
        guard let nextItem else {
            dismiss()
            return
        }

        if let advance = onAdvanceNext ?? advanceToNextItem {
            advance(nextItem.id)
            return
        }

        let nextRoute = Route.item(nextItem.id)
        switch navigation.tab {
        case .library:
            if !navigation.library.isEmpty {
                navigation.library[navigation.library.count - 1] = nextRoute
            } else {
                navigation.open(nextRoute)
            }
        case .shelf:
            if !navigation.shelf.isEmpty {
                navigation.shelf[navigation.shelf.count - 1] = nextRoute
            } else {
                navigation.open(nextRoute)
            }
        }
    }
}

private struct Reveal: ViewModifier {
    @State private var isRevealed: Bool

    init(isNew: Bool) {
        _isRevealed = State(initialValue: !isNew)
    }

    func body(content: Content) -> some View {
        content
            .visualEffect { [isRevealed] visualContent, _ in
                visualContent
                    .offset(y: isRevealed ? 0 : -10)
                    .opacity(isRevealed ? 1 : 0)
                    .blur(radius: isRevealed ? 0 : 5)
            }
            .onAppear {
                guard !isRevealed else {
                    return
                }
                withAnimation(.spring(duration: 0.32, bounce: 0.22)) {
                    isRevealed = true
                }
            }
    }
}

@MainActor
private final class ReleaseOffsetLocker: NSObject {
    var canAdvance = false
    var hasUpcoming = false
    var isPullArmed = false
    var nextItem: LibraryItem?
    private weak var scrollView: UIScrollView?
    private weak var panRecognizer: UIPanGestureRecognizer?
    private var displayLink: CADisplayLink?
    private var onReleasedArmed: ((CGFloat) -> Void)?
    private(set) var lockedOffsetY: CGFloat?

    var isLocked: Bool {
        lockedOffsetY != nil
    }

    func attach(
        to scrollView: UIScrollView,
        onReleasedArmed: @escaping (CGFloat) -> Void
    ) {
        self.onReleasedArmed = onReleasedArmed
        guard self.scrollView !== scrollView else {
            return
        }
        detachRecognizer()
        self.scrollView = scrollView
        let recognizer = scrollView.panGestureRecognizer
        recognizer.addTarget(self, action: #selector(handlePan(_:)))
        panRecognizer = recognizer
    }

    func lock(scrollView: UIScrollView, at offsetY: CGFloat) {
        self.scrollView = scrollView
        lockedOffsetY = offsetY
        scrollView.setContentOffset(
            CGPoint(x: scrollView.contentOffset.x, y: offsetY),
            animated: false
        )
        if displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(holdOffset))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    func unlock() {
        displayLink?.invalidate()
        displayLink = nil
        lockedOffsetY = nil
    }

    func detach() {
        unlock()
        detachRecognizer()
        onReleasedArmed = nil
        scrollView = nil
    }

    private func detachRecognizer() {
        panRecognizer?.removeTarget(self, action: #selector(handlePan(_:)))
        panRecognizer = nil
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard recognizer.state == .ended || recognizer.state == .cancelled,
              let scrollView,
              canAdvance,
              !hasUpcoming,
              isPullArmed else {
            return
        }
        let releaseY = scrollView.contentOffset.y
        lock(scrollView: scrollView, at: releaseY)
        onReleasedArmed?(releaseY)
    }

    @objc private func holdOffset() {
        guard let scrollView, let lockedOffsetY else {
            unlock()
            return
        }
        if abs(scrollView.contentOffset.y - lockedOffsetY) > 0.25 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            scrollView.setContentOffset(
                CGPoint(x: scrollView.contentOffset.x, y: lockedOffsetY),
                animated: false
            )
            CATransaction.commit()
        }
    }
}

@MainActor
private final class TapAdvanceScrollDriver {
    private var displayLink: CADisplayLink?
    private weak var scrollView: UIScrollView?
    private weak var reader: ReaderCoordinator?
    private var startTime: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0.14
    private var startOffsetY: CGFloat = 0
    private var targetOffsetY: CGFloat = 0
    private var startLineY: CGFloat?
    private var targetLineY: CGFloat?
    private var usesEaseInOut = false
    private var onComplete: (() -> Void)?

    func animate(
        scrollView: UIScrollView,
        reader: ReaderCoordinator,
        targetOffsetY: CGFloat,
        fromLineY: CGFloat?,
        toLineY: CGFloat?,
        duration: TimeInterval,
        easeInOut: Bool = false,
        onComplete: (() -> Void)? = nil
    ) {
        cancel()
        self.scrollView = scrollView
        self.reader = reader
        self.startTime = CACurrentMediaTime()
        self.duration = max(duration, 0.01)
        self.startOffsetY = scrollView.contentOffset.y
        self.targetOffsetY = targetOffsetY
        self.startLineY = fromLineY
        self.targetLineY = toLineY
        self.usesEaseInOut = easeInOut
        self.onComplete = onComplete

        if let fromLineY {
            reader.setDirectLineY?(fromLineY, true)
        }

        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func cancel() {
        displayLink?.invalidate()
        displayLink = nil
        reader?.setDirectLineY?(nil, false)
        scrollView = nil
        reader = nil
        onComplete = nil
    }

    @objc private func step() {
        guard let scrollView, let reader else {
            cancel()
            return
        }
        let elapsed = CACurrentMediaTime() - startTime
        let progress = min(max(elapsed / duration, 0), 1)
        let easedValue: Double
        if usesEaseInOut {
            easedValue = progress < 0.5
                ? 4 * progress * progress * progress
                : 1 - pow(-2 * progress + 2, 3) / 2
        } else {
            easedValue = 1 - pow(1 - progress, 3)
        }
        let eased = CGFloat(easedValue)
        let nextOffsetY = startOffsetY + (targetOffsetY - startOffsetY) * eased
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrollView.setContentOffset(
            CGPoint(x: scrollView.contentOffset.x, y: nextOffsetY),
            animated: false
        )
        if let startLineY, let targetLineY {
            if progress < 1 {
                let nextLineY = startLineY + (targetLineY - startLineY) * eased
                reader.setDirectLineY?(nextLineY, true)
            } else {
                reader.setDirectLineY?(targetLineY, false)
            }
        }
        CATransaction.commit()
        if progress >= 1 {
            let completion = onComplete
            displayLink?.invalidate()
            displayLink = nil
            self.scrollView = nil
            self.reader = nil
            self.onComplete = nil
            completion?()
        }
    }
}



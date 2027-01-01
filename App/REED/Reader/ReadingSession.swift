import CorePrimitives
import PlateViewer
import REEDCore
import SwiftUI
import Textual
import REEDDesignSystem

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
    @AppStorage(ReaderAppearance.tapAdvanceLineKey) var tapAdvancesLine = false
    @AppStorage(ReaderAppearance.widthKey) private var width = ReaderWidth.comfortable
    @Namespace private var mediaZoom
    @State private var mediaPresenter = MediaPresenter()
    @State private var tapAdvanceDriver = TapAdvanceScrollDriver()
    @State private var offsetLocker = ReleaseOffsetLocker()
    @State private var completeTask = LatestTask()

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
            onProxyReady: { proxy in
                reader.scroll = { proxy.scrollTo($0, anchor: $1) }
            },
            contentModifier: TextLinesListModifier(isActive: reader.tracksLineLayout) { lines in
                reader.textLinesChanged(lines)
            }
        ) {
            ReadingArticleHeader(reader: reader, document: document)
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
            let activeNextItem = isConfirmingComplete || upcomingArticle != nil ? completingNextItem : nextContinueItem
            NextArticleBubble(
                canAdvance: canAdvance,
                isAdvancing: upcomingArticle != nil,
                isConfirmingComplete: isConfirmingComplete,
                bottomOverscroll: bottomOverscroll,
                nextPull: nextPull,
                nextItem: activeNextItem
            ) {
                if nextPull.triggerManually() {
                    completeArticle(nextItem: activeNextItem)
                }
            }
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
            ReturnToReadingButton(reader: reader, returnTarget: returnTarget)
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

    func fold(of index: Int, in document: ReaderDocument, folded: Set<Int>) -> HeadingFold {
        guard document.holdsBlocks(index), let section = document.sections[index] else {
            return .none
        }
        return folded.contains(index) ? .closed(hidden: section.size) : .open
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

        completeTask.schedule(after: .seconds(REEDMotion.markReadConfirmHold)) {
            library.apply(.setRead(true, itemID: itemID))
            library.send(.saveProgress)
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

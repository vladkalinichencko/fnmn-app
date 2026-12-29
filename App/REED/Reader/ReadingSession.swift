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

struct ReadingSession: View {
    @Environment(LibraryModel.self) private var library
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    let reader: ReaderCoordinator
    var narratedPiece: Int?
    var narrationCursor: NarrationCursor?
    var narrationSegment: NarrationSegment?
    var isMeasuringHeadings = false
    var hiddenHeadingPieces: Set<Int> = []
    var onHeadingFrameChange: ((Int, CGRect) -> Void)?
    @State private var containerWidth: CGFloat = 0
    @State private var columnWidth: CGFloat = 0
    @State private var bottomOverscroll: CGFloat = 0
    @State private var viewportMetrics = ScrollViewportMetrics()
    @State private var isNextArmed = false
    @State private var didTriggerNext = false
    @AppStorage(ReaderAppearance.lineKey) private var showsLine = false
    @AppStorage(ReaderAppearance.columnKey) private var column = ReaderColumn.regular
    @AppStorage(ReaderAppearance.tapAdvanceLineKey) private var tapAdvancesLine = false
    @Namespace private var mediaZoom
    @State private var mediaPresenter = MediaPresenter()

    private static let nextPullThreshold: CGFloat = 72

    var body: some View {
        let document = reader.document
        let visibleIndices = reader.visible
        let activeReadingLine = reader.state.showsLine ? reader.state.line : nil
        let currentPieceIndex = reader.current(in: visibleIndices)
        let annotationsByPiece = library.queries.annotations(for: reader.materialID)
        let progress = library.progress
        let markedReadThroughPiece: Int? = if let activeReadingLine {
            activeReadingLine.fraction == 0
                ? visibleIndices.last { $0 < activeReadingLine.piece }
                : activeReadingLine.fraction >= 1 ? activeReadingLine.piece : nil
        } else {
            progress.readThrough[reader.materialID]
        }
        let findMatches = reader.state.find?.matches ?? []
        let findsByPiece = reader.findsByPiece
        let activeFind = reader.state.find?.current.map { findMatches[$0] }
        let returnTarget = reader.returnTarget()
        let nextContinueItem = library.queries
            .continueItems(library.progress)
            .first { $0.id != reader.materialID && $0.kind != .link && $0.kind != .hub }

        let articleList = PlateScrollList(
            items: visibleIndices,
            id: \.self,
            spacing: 0,
            horizontalPadding: REEDSpacing.gutter,
            topPadding: 0,
            bottomPadding: 80,
            maxContentWidth: containerWidth > 0 ? column.width(in: containerWidth) : nil,
            coordinateSpaceName: Self.column,
            tracksScrollTargets: true,
            tracksTextLines: reader.tracksLineLayout,
            disablesScrollToTop: true,
            onScrollViewReady: { resolvedScrollView in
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
                reader.scrollToY = { [weak resolvedScrollView] targetY in
                    guard let resolvedScrollView else {
                        return
                    }
                    let clampedOffsetY = ReaderCoordinator.clampedContentOffsetY(
                        forTargetY: targetY,
                        contentHeight: resolvedScrollView.contentSize.height,
                        viewportHeight: resolvedScrollView.bounds.height,
                        topInset: resolvedScrollView.adjustedContentInset.top,
                        bottomInset: resolvedScrollView.adjustedContentInset.bottom
                    )
                    UIView.animate(
                        withDuration: 0.13,
                        delay: 0,
                        options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
                    ) {
                        resolvedScrollView.setContentOffset(
                            CGPoint(x: resolvedScrollView.contentOffset.x, y: clampedOffsetY),
                            animated: false
                        )
                    }
                }
            },
            onScrollInteract: {
                reader.noteUserScroll()
            },
            onScrollEnd: {
                if isNextArmed, !didTriggerNext {
                    didTriggerNext = true
                    completeArticle(nextItem: nextContinueItem)
                }
            },
            onBottomOverscrollChange: { overscroll in
                bottomOverscroll = overscroll
                let armed = overscroll >= Self.nextPullThreshold
                if armed != isNextArmed {
                    isNextArmed = armed
                }
            },
            onViewportMetricsChange: { metrics in
                viewportMetrics = metrics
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
                reader.scroll = { proxy.scrollTo($0, anchor: .top) }
            }
        ) {
            articleHeader(document: document)
        } row: { pieceIndex in
            let readShare = activeReadingLine.map {
                progress.readShare(of: pieceIndex, in: reader.materialID, line: $0)
            } ?? (progress.isPieceRead(pieceIndex, of: reader.materialID, current: currentPieceIndex) ? 1 : 0)

            articleRow(
                pieceIndex: pieceIndex,
                document: document,
                activeReadingLine: activeReadingLine,
                readShare: readShare,
                markedReadThroughPiece: markedReadThroughPiece,
                annotationsByPiece: annotationsByPiece,
                findsByPiece: findsByPiece,
                activeFind: activeFind
            )
        } footer: {
            EmptyView()
        } contentOverlay: {
            if activeReadingLine != nil {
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
        .overlay {
            if activeReadingLine != nil {
                ReadingLineView(reader: reader, viewportMetrics: viewportMetrics)
            }
        }
        .overlay(alignment: .bottom) {
            nextArticleBubble(nextItem: nextContinueItem)
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: isNextArmed) { _, armed in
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

    private func articleRow(
        pieceIndex: Int,
        document: ReaderDocument,
        activeReadingLine: ReadingLine?,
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
        .opacity(hiddenHeadingPieces.contains(pieceIndex) ? 0 : 1)
        .environment(
            \.headingFrameReporter,
            isMeasuringHeadings
                ? HeadingFrameReporter(isActive: true) { piece, frame in
                    onHeadingFrameChange?(piece, frame)
                }
                : nil
        )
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
                } else {
                    withAnimation(.smooth(duration: 0.3)) {
                        reader.scroll(returnTarget.piece)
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
        guard document.holdsBlocks(index), let section = document.sections[index] else {
            return .none
        }
        return reader.state.folded.contains(index) ? .closed(hidden: section.size) : .open
    }

    @ViewBuilder
    private func nextArticleBubble(nextItem: LibraryItem?) -> some View {
        let reveal = min(max(bottomOverscroll / Self.nextPullThreshold, 0), 1)
        let dampedPull = bottomOverscroll <= Self.nextPullThreshold
            ? bottomOverscroll * 0.45
            : Self.nextPullThreshold * 0.45 + (bottomOverscroll - Self.nextPullThreshold) * 0.16

        if bottomOverscroll > 6 {
            Button {
                completeArticle(nextItem: nextItem)
            } label: {
                HStack(spacing: REEDSpacing.sm) {
                    Image(systemName: isNextArmed ? "checkmark.circle.fill" : "arrow.up.circle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isNextArmed ? REEDColor.onAccent : .primary)
                    Text(nextItem == nil ? "Mark Read" : "Mark Read & Next")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isNextArmed ? REEDColor.onAccent : .primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background {
                    if isNextArmed {
                        Capsule()
                            .fill(REEDColor.accent)
                    }
                }
                .glassEffect(
                    isNextArmed ? .regular.tint(REEDColor.accent) : .regular,
                    in: .capsule
                )
            }
            .buttonStyle(.plain)
            .scaleEffect(0.82 + 0.18 * reveal + (isNextArmed ? 0.05 : 0))
            .opacity(Double(reveal))
            .offset(y: max(24 - dampedPull, -24))
            .padding(.bottom, REEDSpacing.gutter)
            .animation(REEDMotion.snappy, value: isNextArmed)
        }
    }

    private func completeArticle(nextItem: LibraryItem?) {
        let itemID = reader.materialID
        library.apply(.setRead(true, itemID: itemID))
        Task {
            await library.saveProgress()
        }

        guard let nextItem else {
            dismiss()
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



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
    @State private var showsContents = false
    @State private var isContentsMounted = false
    @State private var contentsReveal: CGFloat = 0
    @Namespace private var contentsTitleSpace

    private static let contentsAnimation = Animation.smooth(duration: 0.38)
    private static let contentsMaxBlur: CGFloat = 12
    private static let contentsBackgroundOpacityDrop: CGFloat = 0.56

    var body: some View {
        let isNarrationActive = narration?.phase.isActive == true

        ReadingSession(reader: reader, narratedPiece: narration?.phase.activePiece)
            .blur(radius: contentsReveal * Self.contentsMaxBlur)
            .opacity(1 - contentsReveal * Self.contentsBackgroundOpacityDrop)
            .allowsHitTesting(!showsContents)
            .overlay {
                if isContentsMounted {
                    ContentsOverlay(
                        reader: reader,
                        isPresented: showsContents,
                        revealProgress: contentsReveal,
                        contentsTitleSpace: contentsTitleSpace,
                        onOpenReady: beginContentsOpen,
                        dismiss: { setContentsVisible(false) }
                    )
                    .allowsHitTesting(showsContents)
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
                        contentsTitleSpace: contentsTitleSpace,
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
            .onDisappear {
                narration?.stop()
                Task {
                    await library.saveProgress()
                }
            }
    }

    private func setContentsVisible(_ visible: Bool) {
        if visible {
            if isContentsMounted {
                withAnimation(Self.contentsAnimation) {
                    showsContents = true
                    contentsReveal = 1
                }
            } else {
                contentsReveal = 0
                isContentsMounted = true
            }
        } else {
            withAnimation(Self.contentsAnimation) {
                showsContents = false
                contentsReveal = 0
            } completion: {
                if !showsContents {
                    isContentsMounted = false
                }
            }
        }
    }

    private func beginContentsOpen() {
        guard isContentsMounted, !showsContents else {
            return
        }
        withAnimation(Self.contentsAnimation) {
            showsContents = true
            contentsReveal = 1
        }
    }

    private func toggleNarration() {
        if let existing = narration, existing.phase.isActive {
            existing.stop()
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

        player.onActivePieceChanged = { piece in
            reader.send(.narratedPiece(piece))
        }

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

private enum ContentsTitleTarget: Hashable {
    case articleTitle
    case heading(Int)
}

private struct SectionTitle: View {
    let reader: ReaderCoordinator
    let showsContents: Bool
    let contentsTitleSpace: Namespace.ID
    let toggleContents: () -> Void

    private static let ghostTitleOpacity = 0.32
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
                    ZStack(alignment: .leading) {
                        Text(headingLabel)
                            .font(.headline)
                            .lineLimit(1)
                            .opacity(showsContents ? Self.ghostTitleOpacity : 0)

                        if !showsContents {
                            Text(headingLabel)
                                .font(.headline)
                                .lineLimit(1)
                                .matchedGeometryEffect(
                                    id: titleTarget,
                                    in: contentsTitleSpace,
                                    properties: .position,
                                    anchor: .topLeading
                                )
                        }
                    }
                    .id(titleTarget)
                    .transition(.blurReplace)
                    .animation(.smooth(duration: 0.35), value: titleTarget)

                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary.opacity(showsContents ? Self.ghostChevronOpacity : 1))
                        .rotationEffect(.degrees(showsContents ? 180 : 0))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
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
    let reader: ReaderCoordinator
    let isPresented: Bool
    let revealProgress: CGFloat
    let contentsTitleSpace: Namespace.ID
    let onOpenReady: () -> Void
    let dismiss: () -> Void

    @ScaledMetric(relativeTo: .title3) private var digitColumnWidth: CGFloat = 14

    private static let maxWaveSteps = 10
    private static let leadRowsBeforeActive = 5
    private static let headingIndentStep: CGFloat = 20

    private var minimumHeadingLevel: Int {
        reader.document.headings.map(\.level).min() ?? 1
    }

    private var titleTarget: ContentsTitleTarget {
        if let passedHeading = reader.passedHeading {
            return .heading(passedHeading.index)
        }
        return .articleTitle
    }

    private var countColumnWidth: CGFloat {
        let maxCount = reader.document.headings.compactMap { reader.document.sections[$0.piece]?.size }.max() ?? 0
        guard maxCount > 0 else {
            return 0
        }
        let digitCount = max(String(maxCount).count, 1)
        return digitColumnWidth * CGFloat(digitCount) + REEDSpacing.xs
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
        let matchedTarget = titleTarget
        let resolvedCountColumnWidth = countColumnWidth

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
                followAnchor: .center
            ) {
                articleTitleHeader(
                    isMatched: matchedTarget == .articleTitle,
                    waveCount: waveCount
                )
            } row: { heading in
                let headingIndex = headingPositions[heading.piece] ?? 0
                let rowIndex = headingIndex + 1
                let waveIndex = max(rowIndex - waveStartIndex, 0)
                let depth = max(heading.level - baseLevel, 0)
                let isRead = activeHeadingPiece.map { heading.piece < $0 } ?? false
                let indent = CGFloat(depth) * Self.headingIndentStep
                let headingTitle = reader.headingTitle(at: heading.piece)
                    ?? MarkedMarkdown.plainText(heading.title, baseURL: nil)
                let sectionCount = reader.document.sections[heading.piece]?.size
                let rowTarget = ContentsTitleTarget.heading(heading.piece)
                let isMatched = rowTarget == matchedTarget

                Button {
                    dismiss()
                    reader.send(.jumpToHeading(heading.piece))
                } label: {
                    HStack(alignment: .lastTextBaseline, spacing: REEDSpacing.sm) {
                        matchedTitleText(
                            headingTitle,
                            target: rowTarget,
                            isMatched: isMatched
                        )
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .opacity(isRead ? REEDColor.readOpacity : 1)
                        .modifier(
                            ContentsRevealRow(
                                progress: revealProgress,
                                waveIndex: waveIndex,
                                waveCount: waveCount,
                                isPinned: isMatched
                            )
                        )

                        if resolvedCountColumnWidth > 0 {
                            ZStack(alignment: .leading) {
                                if let sectionCount, sectionCount > 0 {
                                    Text(sectionCount, format: .number)
                                        .foregroundStyle(REEDColor.metaText)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                }
                            }
                            .frame(width: resolvedCountColumnWidth, alignment: .leading)
                            .opacity(isRead ? REEDColor.readOpacity : 1)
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
                    .font(headingFont(for: depth))
                    .padding(.leading, REEDSpacing.gutter + indent)
                    .padding(.trailing, REEDSpacing.gutter)
                    .padding(.vertical, depth == 0 ? REEDSpacing.md : REEDSpacing.sm)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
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
        waveCount: Int
    ) -> some View {
        Button(action: dismiss) {
            matchedTitleText(
                reader.title,
                target: .articleTitle,
                isMatched: isMatched
            )
            .font(REEDTypography.sectionTitle)
            .foregroundStyle(.primary)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, REEDSpacing.gutter)
            .padding(.top, REEDSpacing.sm)
            .padding(.bottom, REEDSpacing.md)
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
    }

    @ViewBuilder
    private func matchedTitleText(
        _ title: String,
        target: ContentsTitleTarget,
        isMatched: Bool
    ) -> some View {
        if isMatched {
            if isPresented {
                Text(title)
                    .matchedGeometryEffect(
                        id: target,
                        in: contentsTitleSpace,
                        properties: .position,
                        anchor: .topLeading
                    )
            } else {
                Text(title)
                    .hidden()
            }
        } else {
            Text(title)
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

private struct ContentsRevealRow: ViewModifier, @preconcurrency Animatable {
    var progress: CGFloat
    let waveIndex: Int
    let waveCount: Int
    let isPinned: Bool

    private static let rowRevealSpan: CGFloat = 0.45
    private static let maxRevealBlur: CGFloat = 6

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
        let clampedProgress = min(max(progress, 0), 1)
        let maxDelay = max(1 - Self.rowRevealSpan, 0)
        let normalizedIndex: CGFloat
        if waveCount > 1 {
            normalizedIndex = CGFloat(min(max(waveIndex, 0), waveCount - 1)) / CGFloat(waveCount - 1)
        } else {
            normalizedIndex = 0
        }
        let start = normalizedIndex * maxDelay
        return min(max((clampedProgress - start) / Self.rowRevealSpan, 0), 1)
    }
}

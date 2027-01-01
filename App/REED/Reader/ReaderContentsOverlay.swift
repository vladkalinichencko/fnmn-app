import PlateViewer
import REEDCore
import REEDDesignSystem
import SwiftUI

struct ContentsOverlay: View {
    @Environment(LibraryModel.self) private var library
    let reader: ReaderCoordinator
    let revealProgress: CGFloat
    let onOpenReady: () -> Void
    let onSelectHeading: (Int) -> Void
    let dismiss: () -> Void

    private static let maxWaveSteps = 10
    private static let leadRowsBeforeActive = 5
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
        activeHeadingPiece: Int?,
        furthestReadPiece: Int?
    ) -> Bool {
        if !shares.isEmpty {
            return shares.contains { $0 >= 1 }
        }
        if let furthestReadPiece, headingPiece < furthestReadPiece {
            return true
        }
        return activeHeadingPiece.map { headingPiece < $0 } ?? false
    }

    private func sectionShares(
        for headings: [ArticleHeading],
        activeReadingLine: ReadingLine?,
        currentPieceIndex: Int?
    ) -> [(pieces: [Int], shares: [Double])] {
        headings.enumerated().map { headingIndex, heading in
            let nextHeadingPiece = headingIndex + 1 < headings.count
                ? headings[headingIndex + 1].piece
                : reader.document.blocks.count
            let pieces = pieceIndices(from: heading.piece + 1, upTo: nextHeadingPiece)
            let shares = pieces.map { pieceIndex in
                readShare(
                    of: pieceIndex,
                    activeReadingLine: activeReadingLine,
                    currentPieceIndex: currentPieceIndex
                )
            }
            return (pieces: pieces, shares: shares)
        }
    }

    private func highestReadPiece(
        introPieces: [Int],
        introShares: [Double],
        sections: [(pieces: [Int], shares: [Double])]
    ) -> Int? {
        var furthest: Int?
        for (pieceIndex, share) in zip(introPieces, introShares) where share >= 1 {
            furthest = max(furthest ?? pieceIndex, pieceIndex)
        }
        for section in sections {
            for (pieceIndex, share) in zip(section.pieces, section.shares) where share >= 1 {
                furthest = max(furthest ?? pieceIndex, pieceIndex)
            }
        }
        return furthest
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
        let sectionSharesByIndex = sectionShares(
            for: headings,
            activeReadingLine: activeReadingLine,
            currentPieceIndex: currentPieceIndex
        )
        let furthestReadPiece = highestReadPiece(
            introPieces: introPieces,
            introShares: introShares,
            sections: sectionSharesByIndex
        )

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
                onFollowComplete: activeHeadingPiece == nil ? nil : onOpenReady,
                disablesScrollToTop: true
            ) {
                articleTitleHeader(
                    introShares: introShares,
                    activeHeadingPiece: activeHeadingPiece,
                    furthestReadPiece: furthestReadPiece,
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
                let sectionShares = sectionSharesByIndex[headingIndex].shares
                let isRead = isSectionRead(
                    shares: sectionShares,
                    headingPiece: heading.piece,
                    activeHeadingPiece: activeHeadingPiece,
                    furthestReadPiece: furthestReadPiece
                )

                VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                    Button {
                        onSelectHeading(heading.piece)
                    } label: {
                        Text(headingTitle)
                            .font(headingFont(for: depth))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .opacity(isRead ? REEDColor.readOpacity : 1)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)

                    if !sectionShares.isEmpty {
                        ContentsChapterBars(shares: sectionShares)
                    }
                }
                .padding(.leading, REEDSpacing.gutter + indent)
                .padding(.trailing, REEDSpacing.gutter)
                .padding(.vertical, depth == 0 ? REEDSpacing.sm : REEDSpacing.xs)
                .modifier(
                    ContentsRevealRow(
                        progress: revealProgress,
                        waveIndex: waveIndex,
                        waveCount: waveCount
                    )
                )
            } footer: {
                EmptyView()
            } contentOverlay: {
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if activeHeadingPiece == nil {
                onOpenReady()
            }
        }
    }

    private func articleTitleHeader(
        introShares: [Double],
        activeHeadingPiece: Int?,
        furthestReadPiece: Int?,
        waveCount: Int
    ) -> some View {
        let isRead = isSectionRead(
            shares: introShares,
            headingPiece: -1,
            activeHeadingPiece: activeHeadingPiece,
            furthestReadPiece: furthestReadPiece
        )

        return VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            Button(action: dismiss) {
                Text(reader.title)
                    .font(REEDTypography.sectionTitle)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(isRead ? REEDColor.readOpacity : 1)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if !introShares.isEmpty {
                ContentsChapterBars(shares: introShares)
            }
        }
        .padding(.horizontal, REEDSpacing.gutter)
        .padding(.top, REEDSpacing.sm)
        .padding(.bottom, REEDSpacing.md)
        .modifier(
            ContentsRevealRow(
                progress: revealProgress,
                waveIndex: 0,
                waveCount: waveCount
            )
        )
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

private struct ContentsChapterBars: View {
    let shares: [Double]

    private static let dotSize: CGFloat = 6
    private static let dotSpacing: CGFloat = 5

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Self.dotSpacing) {
                ForEach(shares.indices, id: \.self) { index in
                    chapterDot(share: min(max(shares[index], 0), 1))
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func chapterDot(share: Double) -> some View {
        Circle()
            .fill(Color.primary.opacity(share >= 1 ? REEDColor.readOpacity : 1))
            .frame(width: Self.dotSize, height: Self.dotSize)
    }
}

private struct ContentsRevealRow: ViewModifier, @preconcurrency Animatable {
    var progress: CGFloat
    let waveIndex: Int
    let waveCount: Int

    private static let rowRevealSpan: CGFloat = 0.30
    private static let maxRevealBlur: CGFloat = 8
    private static let revealDropOffset: CGFloat = 12

    var animatableData: CGFloat {
        get {
            progress
        }
        set {
            progress = newValue
        }
    }

    func body(content: Content) -> some View {
        let rowProgress = localProgress
        let remaining = 1 - rowProgress
        content
            .opacity(rowProgress < 1 ? Double(rowProgress) : 1)
            .offset(y: rowProgress < 1 ? -remaining * Self.revealDropOffset : 0)
            .blur(radius: rowProgress < 1 ? remaining * Self.maxRevealBlur : 0)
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

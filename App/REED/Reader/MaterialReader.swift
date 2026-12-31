import REEDCore
import SwiftUI
import Textual
import REEDDesignSystem

struct MaterialReader: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ServerLink.self) private var server
    let reader: ReaderCoordinator
    var sourceURL: URL?
    var ownsChrome = true
    var upcomingArticle: ReaderCoordinator?
    var smoothResumePiece: Int?
    var onFinishAdvance: (() -> Void)?
    @State private var narration: AudioNarrationPlayer?
    @State private var speedPlayer = SpeedPlayer()
    @State private var contentsPhase = ContentsPhase.closed
    @State private var contentsReveal: CGFloat = 0
    @State private var contentsTransitionID = 0

    private static let contentsAnimation = REEDMotion.contentsReveal
    private static let contentsCloseAnimation = REEDMotion.smooth
    private static let contentsMaxBlur: CGFloat = 12
    private static let contentsBackgroundOpacityDrop: CGFloat = 0.56

    private var isContentsMounted: Bool {
        contentsPhase != .closed
    }

    private var showsContents: Bool {
        contentsPhase == .open
    }

    var body: some View {
        let isNarrationActive = narration?.phase.isActive == true
        let activeNarrationPiece = narration?.phase.activePiece
        let activeNarrationCursor = activeNarrationPiece.flatMap { piece in
            narration?.cursor?.piece == piece ? narration?.cursor : nil
        }
        let activeNarrationSegment = activeNarrationPiece.flatMap { piece in
            narration?.segment(forPiece: piece)
        }

        let activeContent = Group {
            if let speedStart = reader.state.speedStart {
                SpeedReader(reader: reader, player: speedPlayer, start: speedStart)
            } else {
                ReadingSession(
                    reader: reader,
                    narratedPiece: activeNarrationPiece,
                    narrationCursor: activeNarrationCursor,
                    narrationSegment: activeNarrationSegment,
                    upcomingArticle: upcomingArticle,
                    smoothResumePiece: smoothResumePiece,
                    onFinishAdvance: onFinishAdvance
                )
            }
        }

        Group {
            if contentsReveal > 0 {
                activeContent
                    .blur(radius: contentsReveal * Self.contentsMaxBlur)
                    .opacity(1 - contentsReveal * Self.contentsBackgroundOpacityDrop)
            } else {
                activeContent
            }
        }
        .allowsHitTesting(!showsContents)
        .overlay {
            if isContentsMounted {
                ContentsOverlay(
                    reader: reader,
                    revealProgress: contentsReveal,
                    onOpenReady: beginContentsReveal,
                    onSelectHeading: dismissAndJump,
                    dismiss: { setContentsVisible(false) }
                )
                .allowsHitTesting(showsContents)
            }
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            if reader.state.speedStart == nil, reader.state.find != nil {
                FindBar(reader: reader)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if reader.state.speedStart == nil, let narration, narration.phase.isActive {
                AudioNarrationBar(player: narration)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.22), value: reader.state.find != nil)
        .animation(.smooth(duration: 0.24), value: isNarrationActive)
        .modifier(ReaderAppearanceModifier())
        .modifier(
            ReaderChromeModifier(
                ownsChrome: ownsChrome,
                reader: reader,
                sourceURL: sourceURL,
                headingTitle: currentHeadingTitle,
                isNarrationActive: isNarrationActive,
                speedPlayer: speedPlayer,
                toggleContents: { setContentsVisible(!showsContents) },
                onListen: toggleNarration
            )
        )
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
        #if DEBUG && targetEnvironment(simulator)
        .task {
            let qaRoute = ProcessInfo.processInfo.environment["REED_UI_QA_ROUTE"] ?? ""
            guard !qaRoute.isEmpty else {
                return
            }
            try? await Task.sleep(for: .milliseconds(700))
            switch qaRoute {
            case "reader-contents":
                setContentsVisible(true)
            case "reader-note":
                if let firstTextPiece = reader.document.plates.first(where: { index in
                    if case .text = reader.document.blocks[index] {
                        return true
                    }
                    return false
                }) {
                    reader.send(.plate(.note(firstTextPiece)))
                }
            case "reader-speed-h", "reader-speed-v", "reader-speed-h2", "reader-speed-v2", "reader-speed-bubble":
                reader.send(.speedReading(true))
            default:
                break
            }
        }
        #endif
    }

    private func setContentsVisible(_ visible: Bool) {
        if visible {
            switch contentsPhase {
            case .closed:
                contentsTransitionID &+= 1
                contentsReveal = 0
                contentsPhase = .open
                withAnimation(REEDMotion.contentsToggle) {
                    reader.isContentsOpen = true
                }
            case .closing:
                animateContents(to: true)
            case .open:
                break
            }
        } else {
            guard contentsPhase == .open else {
                return
            }
            animateContents(to: false)
        }
    }

    private func beginContentsReveal() {
        guard contentsPhase == .open, contentsReveal == 0 else {
            return
        }
        animateContents(to: true)
    }

    private func dismissAndJump(to headingPiece: Int) {
        contentsTransitionID &+= 1
        let transitionID = contentsTransitionID
        contentsPhase = .closing
        withAnimation(REEDMotion.contentsToggle) {
            reader.isContentsOpen = false
        }
        if reader.state.speedStart != nil {
            Task {
                await speedPlayer.jump(toHeading: headingPiece, in: reader.document)
                if let shownLine = speedPlayer.shown {
                    reader.send(.speedRead(shownLine))
                }
            }
        } else {
            reader.send(.jumpToHeading(headingPiece))
        }
        withAnimation(Self.contentsCloseAnimation, completionCriteria: .removed) {
            contentsReveal = 0
        } completion: {
            if transitionID == contentsTransitionID, contentsPhase == .closing {
                contentsPhase = .closed
            }
        }
    }

    private func animateContents(to targetVisible: Bool) {
        contentsTransitionID &+= 1
        let transitionID = contentsTransitionID
        contentsPhase = targetVisible ? .open : .closing
        withAnimation(REEDMotion.contentsToggle) {
            reader.isContentsOpen = targetVisible
        }
        let animation = targetVisible ? Self.contentsAnimation : Self.contentsCloseAnimation
        let targetProgress: CGFloat = targetVisible ? 1 : 0

        DispatchQueue.main.async {
            guard transitionID == contentsTransitionID else {
                return
            }
            withAnimation(animation, completionCriteria: .removed) {
                contentsReveal = targetProgress
            } completion: {
                guard transitionID == contentsTransitionID, !targetVisible else {
                    return
                }
                contentsPhase = .closed
            }
        }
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
        if let speedStart = reader.state.speedStart {
            return reader.sectionTitle(before: speedPlayer.token?.block ?? speedStart.piece)
        }
        if let passedHeading = reader.passedHeading {
            return reader.headingTitle(at: passedHeading.index)
                ?? MarkedMarkdown.plainText(passedHeading.title, baseURL: nil)
        }
        return reader.title
    }
}

private enum ContentsPhase: Equatable {
    case closed
    case open
    case closing
}

struct ReaderHeaderTitle: View {
    let text: String

    var body: some View {
        ReaderHeaderTitleView(text: text)
            .frame(minWidth: 0, idealWidth: 1000, maxWidth: .infinity, alignment: .leading)
            .frame(height: 28)
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct ReaderHeaderTitleView: UIViewRepresentable {
    let text: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.font = UIFont.preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.text = text
        context.coordinator.displayedText = text
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        guard context.coordinator.displayedText != text else {
            return
        }
        let previousText = context.coordinator.displayedText
        context.coordinator.displayedText = text
        if previousText != nil {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.28
            transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            label.layer.add(transition, forKey: "headerTitleFade")
        }
        label.text = text
    }

    final class Coordinator {
        var displayedText: String?
    }
}

struct ReaderHeaderChevron: View {
    var isOpen = false

    var body: some View {
        ReaderHeaderChevronView(isOpen: isOpen)
            .frame(width: 24, height: 24)
            .accessibilityLabel(isOpen ? "Close Contents" : "Open Contents")
    }
}

private struct ReaderHeaderChevronView: UIViewRepresentable {
    let isOpen: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIImageView {
        let imageView = UIImageView()
        let configuration = UIImage.SymbolConfiguration(textStyle: .caption2, scale: .default)
            .applying(UIImage.SymbolConfiguration(weight: .semibold))
        imageView.image = UIImage(systemName: "chevron.down", withConfiguration: configuration)
        imageView.contentMode = .center
        imageView.tintColor = UIColor { traits in
            let alpha: CGFloat = 0.72
            return traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(alpha)
                : UIColor.black.withAlphaComponent(alpha)
        }
        imageView.transform = isOpen ? CGAffineTransform(rotationAngle: .pi) : .identity
        context.coordinator.displayedOpen = isOpen
        return imageView
    }

    func updateUIView(_ imageView: UIImageView, context: Context) {
        guard context.coordinator.displayedOpen != isOpen else {
            return
        }
        let targetTransform = isOpen ? CGAffineTransform(rotationAngle: .pi) : .identity
        context.coordinator.displayedOpen = isOpen
        UIView.animate(
            withDuration: 0.34,
            delay: 0,
            usingSpringWithDamping: 0.84,
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            imageView.transform = targetTransform
        }
    }

    final class Coordinator {
        var displayedOpen: Bool?
    }
}

private struct SectionTitleButton: View {
    let reader: ReaderCoordinator
    var activeTitleOverride: String?
    let toggleContents: () -> Void

    private var passedHeading: (index: Int, title: String)? {
        reader.passedHeading
    }

    private var headingLabel: String {
        if let activeTitleOverride {
            return activeTitleOverride
        }
        if let passedHeading {
            return reader.headingTitle(at: passedHeading.index)
                ?? MarkedMarkdown.plainText(passedHeading.title, baseURL: nil)
        }
        return reader.title
    }

    var body: some View {
        if reader.document.headings.isEmpty {
            if let activeTitleOverride {
                ReaderHeaderTitle(text: activeTitleOverride)
            } else if let passedHeading {
                let headingTitle = reader.headingTitle(at: passedHeading.index)
                    ?? MarkedMarkdown.plainText(passedHeading.title, baseURL: nil)
                ReaderHeaderTitle(text: headingTitle)
            }
        } else {
            Button(action: toggleContents) {
                ReaderHeaderTitle(text: reader.isContentsOpen ? "Contents" : headingLabel)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct ContentsChevronButton: View {
    let reader: ReaderCoordinator
    let toggleContents: () -> Void

    var body: some View {
        Button(action: toggleContents) {
            ReaderHeaderChevron(isOpen: reader.isContentsOpen)
        }
    }
}

private struct ReaderChromeModifier: ViewModifier {
    let ownsChrome: Bool
    let reader: ReaderCoordinator
    let sourceURL: URL?
    let headingTitle: String
    let isNarrationActive: Bool
    let speedPlayer: SpeedPlayer
    let toggleContents: () -> Void
    let onListen: () -> Void

    func body(content: Content) -> some View {
        content
            .navigationBarTitleDisplayMode(.inline)
            #if targetEnvironment(macCatalyst)
            .navigationTitle(ownsChrome ? headingTitle : "")
            #endif
            .toolbar {
                if ownsChrome {
                    #if !targetEnvironment(macCatalyst)
                    ToolbarItem(placement: .title) {
                        SectionTitleButton(
                            reader: reader,
                            activeTitleOverride: reader.state.speedStart.map { speedStart in
                                reader.sectionTitle(before: speedPlayer.token?.block ?? speedStart.piece)
                            },
                            toggleContents: toggleContents
                        )
                        .frame(minWidth: 0, idealWidth: 1000, maxWidth: .infinity, alignment: .leading)
                    }
                    #endif

                    if !reader.document.headings.isEmpty {
                        ToolbarItem(placement: .topBarTrailing) {
                            ContentsChevronButton(
                                reader: reader,
                                toggleContents: toggleContents
                            )
                        }
                        .sharedBackgroundVisibility(.hidden)
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        ReaderMenu(
                            reader: reader,
                            page: sourceURL,
                            isListening: isNarrationActive,
                            onListen: onListen,
                            speedPlayer: speedPlayer
                        )
                    }
                }
            }
    }
}

private struct ContentsOverlay: View {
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
                ForEach(Array(shares.enumerated()), id: \.offset) { _, share in
                    chapterDot(share: min(max(share, 0), 1))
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

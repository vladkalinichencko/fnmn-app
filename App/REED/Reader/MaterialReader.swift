import CorePrimitives
import PlateViewer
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
    @State private var contentsTask = LatestTask()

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
            library.send(.saveProgress)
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
            speedPlayer.send(
                .jumpToHeading(headingPiece, in: reader.document) { shownLine in
                    reader.send(.speedRead(shownLine))
                }
            )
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

        contentsTask.replace {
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

struct ReaderHeaderChevron: View {
    var isOpen = false

    var body: some View {
        ReaderHeaderChevronView(isOpen: isOpen)
            .frame(width: 24, height: 24)
            .accessibilityLabel(isOpen ? "Close Contents" : "Open Contents")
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

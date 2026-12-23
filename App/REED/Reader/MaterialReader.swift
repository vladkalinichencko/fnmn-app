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

    var body: some View {
        let isNarrationActive = narration?.phase.isActive == true

        ReadingSession(reader: reader, narratedPiece: narration?.phase.activePiece)
            .blur(radius: showsContents ? 16 : 0)
            .overlay {
                if showsContents {
                    ContentsOverlay(reader: reader) {
                        withAnimation(REEDMotion.smooth) {
                            showsContents = false
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            }
            .animation(REEDMotion.smooth, value: showsContents)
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
                    SectionTitle(reader: reader, showsContents: $showsContents)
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

private struct SectionTitle: View {
    let reader: ReaderCoordinator
    @Binding var showsContents: Bool

    private var passedHeading: (index: Int, title: String)? {
        reader.passedHeading
    }

    var body: some View {
        if reader.document.headings.isEmpty {
            plainTitle
        } else {
            Button {
                withAnimation(REEDMotion.smooth) {
                    showsContents.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    titleText
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsContents ? 180 : 0))
                        .animation(.snappy(duration: 0.2), value: showsContents)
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

    private var titleText: some View {
        let headingLabel = passedHeading.map { heading in
            reader.headingTitle(at: heading.index) ?? MarkedMarkdown.plainText(heading.title, baseURL: nil)
        } ?? reader.title
        let transitionID = passedHeading?.index ?? -1

        return ZStack(alignment: .leading) {
            Text(headingLabel)
                .font(.headline)
                .lineLimit(1)
                .id(transitionID)
                .transition(.blurReplace)
        }
        .animation(.smooth(duration: 0.35), value: transitionID)
    }
}

private struct ContentsOverlay: View {
    let reader: ReaderCoordinator
    let dismiss: () -> Void

    private var minimumHeadingLevel: Int {
        reader.document.headings.map(\.level).min() ?? 1
    }

    var body: some View {
        let activeHeadingPiece = reader.activeHeading
        let baseLevel = minimumHeadingLevel

        ZStack {
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                Rectangle()
                    .fill(REEDColor.canvas.opacity(0.45))
            }
            .ignoresSafeArea()
            .onTapGesture(perform: dismiss)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .center) {
                            Text("Contents")
                                .font(.title2.weight(.bold))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                            REEDIconButton("Close", systemImage: "xmark", size: .control, variant: .glass, action: dismiss)
                        }
                        .padding(.horizontal, REEDSpacing.gutter)
                        .padding(.top, REEDSpacing.sm)
                        .padding(.bottom, REEDSpacing.md)

                        ForEach(reader.document.headings) { heading in
                            let depth = max(heading.level - baseLevel, 0)
                            let isCurrent = heading.piece == activeHeadingPiece
                            let isRead = activeHeadingPiece.map { heading.piece < $0 } ?? false
                            let indent = CGFloat(depth) * 20
                            let headingTitle = reader.headingTitle(at: heading.piece)
                                ?? MarkedMarkdown.plainText(heading.title, baseURL: nil)

                            Button {
                                dismiss()
                                reader.send(.jumpToHeading(heading.piece))
                            } label: {
                                HStack(spacing: REEDSpacing.sm) {
                                    Text(headingTitle)
                                        .font(headingFont(for: depth))
                                        .foregroundStyle(.primary)
                                        .opacity(isRead ? REEDColor.readOpacity : 1)
                                        .lineLimit(3)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    if isCurrent {
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(REEDColor.accent)
                                    }
                                }
                                .padding(.leading, REEDSpacing.gutter + indent)
                                .padding(.trailing, REEDSpacing.gutter)
                                .padding(.vertical, depth == 0 ? 12 : 9)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .id(heading.piece)
                        }
                    }
                    .padding(.vertical, REEDSpacing.section)
                    .frame(maxWidth: REEDMetrics.listMaxWidth, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
                .onAppear {
                    if let activeHeadingPiece {
                        proxy.scrollTo(activeHeadingPiece, anchor: .center)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func headingFont(for depth: Int) -> Font {
        switch depth {
        case 0:
            return .title3.weight(.bold)
        case 1:
            return .headline.weight(.semibold)
        default:
            return .body
        }
    }
}

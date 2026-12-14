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

    var body: some View {
        let isNarrationActive = narration?.phase.isActive == true

        ReadingSession(reader: reader, narratedPiece: narration?.phase.activePiece)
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
                    SectionTitle(reader: reader)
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
    @State private var showsContents = false

    private var passedHeading: (index: Int, title: String)? {
        reader.passedHeading
    }

    var body: some View {
        if reader.document.headings.isEmpty {
            plainTitle
        } else {
            Button {
                showsContents.toggle()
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
            .popover(isPresented: $showsContents, arrowEdge: .top) {
                ContentsPopover(reader: reader) {
                    showsContents = false
                }
                .presentationCompactAdaptation(.popover)
            }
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

private struct ContentsPopover: View {
    let reader: ReaderCoordinator
    let dismiss: () -> Void

    private var minimumHeadingLevel: Int {
        reader.document.headings.map(\.level).min() ?? 1
    }

    var body: some View {
        let activeHeadingPiece = reader.activeHeading
        let baseLevel = minimumHeadingLevel

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(reader.document.headings) { heading in
                        let isCurrent = heading.piece == activeHeadingPiece
                        let indent = CGFloat(max(heading.level - baseLevel, 0)) * 14
                        let headingTitle = reader.headingTitle(at: heading.piece)
                            ?? MarkedMarkdown.plainText(heading.title, baseURL: nil)

                        Button {
                            dismiss()
                            reader.send(.jumpToHeading(heading.piece))
                        } label: {
                            HStack(spacing: 8) {
                                Text(headingTitle)
                                    .font(heading.level == baseLevel ? .subheadline.weight(.semibold) : .subheadline)
                                    .foregroundStyle(isCurrent ? REEDColor.accent : .primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                if isCurrent {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(REEDColor.accent)
                                }
                            }
                            .padding(.leading, 12 + indent)
                            .padding(.trailing, 12)
                            .padding(.vertical, 8)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .id(heading.piece)
                    }
                }
                .padding(.vertical, 8)
            }
            .onAppear {
                if let activeHeadingPiece {
                    proxy.scrollTo(activeHeadingPiece, anchor: .center)
                }
            }
        }
        .frame(width: 300)
        .frame(maxHeight: 420)
    }
}

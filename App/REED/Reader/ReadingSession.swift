import REEDCore
import SwiftUI
import Textual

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
    @State private var containerWidth: CGFloat = 0
    @State private var columnWidth: CGFloat = 0
    @AppStorage(ReaderAppearance.lineKey) private var showsLine = false
    @AppStorage(ReaderAppearance.columnKey) private var column = ReaderColumn.regular
    @Namespace private var mediaZoom
    @State private var mediaPresenter = MediaPresenter()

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

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let leadIndex = document.lead,
                       case let .image(_, imagePath) = document.blocks[leadIndex] {
                        let coverImageURL = reader.baseURL.appending(path: imagePath)
                        LeadImage(url: coverImageURL)
                            .opensMedia(coverImageURL)
                            .padding(.bottom, Tokens.gap)
                    }

                    MaterialHeader(title: reader.title, source: reader.source)
                        .padding(.bottom, 2 * Tokens.gap)

                    ForEach(visibleIndices, id: \.self) { pieceIndex in
                        let readShare = activeReadingLine.map {
                            progress.readShare(of: pieceIndex, in: reader.materialID, line: $0)
                        } ?? (progress.isPieceRead(pieceIndex, of: reader.materialID, current: currentPieceIndex) ? 1 : 0)

                        BlockView(
                            block: document.blocks[pieceIndex],
                            index: pieceIndex,
                            baseURL: reader.baseURL,
                            mode: reader.state.mode,
                            readShare: readShare,
                            markedReadThrough: markedReadThroughPiece == pieceIndex,
                            annotations: annotationsByPiece[pieceIndex] ?? [],
                            fold: fold(of: pieceIndex, in: document),
                            finds: findsByPiece[pieceIndex] ?? [],
                            activeFind: activeFind?.piece == pieceIndex ? activeFind?.span : nil
                        )
                        .equatable()
                        .overlay {
                            if narratedPiece == pieceIndex {
                                RoundedRectangle(cornerRadius: Tokens.plateRadius, style: .continuous)
                                    .strokeBorder(Tokens.accent.opacity(0.65), lineWidth: 2)
                                    .allowsHitTesting(false)
                            }
                        }
                        .padding(.bottom, Tokens.gap)
                        .modifier(RowFrameTracker(active: activeReadingLine != nil, index: pieceIndex, reader: reader))
                        .modifier(Reveal(isNew: reader.revealed.contains(pieceIndex)))
                        .id(pieceIndex)
                    }

                    endOfArticleFooter(nextItem: nextContinueItem)
                        .padding(.top, Tokens.gap)
                }
                .scrollTargetLayout()
                .modifier(TextLinesTracker(active: activeReadingLine != nil, reader: reader))
                .overlay(alignment: .bottomTrailing) {
                if let returnTarget {
                    Button {
                        withAnimation(.smooth(duration: 0.3)) {
                            proxy.scrollTo(returnTarget.piece, anchor: .top)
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
                    .padding(.trailing, Tokens.gutter)
                    .padding(.bottom, Tokens.gutter)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.22), value: returnTarget)
            .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    columnWidth = $0
                }
                .padding(.horizontal, Tokens.gutter)
                .padding(.bottom, 80)
                .frame(maxWidth: containerWidth > 0 ? column.width(in: containerWidth) : .infinity)
                .frame(maxWidth: .infinity)
                .overlay {
                    if activeReadingLine != nil {
                        ReadingLineView(reader: reader)
                    }
                }
                .coordinateSpace(.named(Self.column))
            }
            .overlay(alignment: .bottomTrailing) {
                if let returnTarget {
                    Button {
                        withAnimation(.smooth(duration: 0.3)) {
                            proxy.scrollTo(returnTarget.piece, anchor: .top)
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
                    .padding(.trailing, Tokens.gutter)
                    .padding(.bottom, Tokens.gutter)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.22), value: returnTarget)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                containerWidth = $0
            }
            .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.01) { visiblePieceIndices in
                reader.shownChanged(visiblePieceIndices)
                if let topPieceIndex = visiblePieceIndices.min() {
                    reader.send(.scrolled(topPieceIndex))
                }
            }
            .onChange(of: showsLine) {
                reader.send(.showLine(showsLine))
            }
            .animation(.easeOut(duration: 0.3)) {
                $0.opacity(reader.state.hidesColumn ? 0 : 1)
            }
            .task(id: ObjectIdentifier(reader)) {
                reader.scroll = { proxy.scrollTo($0, anchor: .top) }
                await Task.yield()
                reader.send(.opened)
            }
        }
        .environment(reader)
        .presentsMedia(mediaPresenter)
        .environment(\.mediaZoom, mediaZoom)
        .environment(\.mediaPresenter, mediaPresenter)
        .environment(\.plateTextWidth, columnWidth > 0 ? columnWidth - 2 * Tokens.tilePadding : nil)
        .environment(\.openURL, OpenURLAction { destinationURL in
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

    private func fold(of index: Int, in document: ReaderDocument) -> HeadingFold {
        guard document.holdsBlocks(index), let section = document.sections[index] else {
            return .none
        }
        return reader.state.folded.contains(index) ? .closed(hidden: section.size) : .open
    }

    private func endOfArticleFooter(nextItem: LibraryItem?) -> some View {
        Button {
            completeArticle(nextItem: nextItem)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Tokens.accent)

                VStack(alignment: .leading, spacing: 2) {
                    Text(nextItem == nil ? "Mark Read & Go Back" : "Mark Read & Open Next")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if let nextItem {
                        Text(nextItem.title)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: nextItem == nil ? "chevron.left" : "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(Tokens.tilePadding)
            .contentShape(.rect)
            .plate(cornerRadius: Tokens.plateRadius)
        }
        .buttonStyle(.plain)
    }

    private func completeArticle(nextItem: LibraryItem?) {
        library.apply(.setRead(true, itemID: reader.materialID))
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

private struct RowFrameTracker: ViewModifier {
    let active: Bool
    let index: Int
    let reader: ReaderCoordinator

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content.onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(ReadingSession.column))
            } action: {
                reader.rowChanged(index, $0)
            }
        } else {
            content
        }
    }
}

private struct TextLinesTracker: ViewModifier {
    let active: Bool
    let reader: ReaderCoordinator

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content.textual.onTextLinesChange {
                reader.textLinesChanged($0)
            }
        } else {
            content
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



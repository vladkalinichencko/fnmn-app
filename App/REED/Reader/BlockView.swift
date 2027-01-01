import AVKit
import REEDCore
import SwiftUI
import Textual
import REEDDesignSystem

enum NarrationBlockAppearance: Equatable {
    case none
    case spoken
    case active(cursor: NarrationCursor?, segment: NarrationSegment?)
    case upcoming

    var containerOpacity: Double? {
        switch self {
        case .none:
            return nil
        case .spoken:
            return REEDColor.readOpacity
        case .active:
            return 1
        case .upcoming:
            return REEDColor.narrationDimmedOpacity
        }
    }

    var activeCursor: NarrationCursor? {
        if case let .active(cursor, _) = self {
            return cursor
        }
        return nil
    }

    var activeSegment: NarrationSegment? {
        if case let .active(_, segment) = self {
            return segment
        }
        return nil
    }
}

struct BlockView: View, Equatable {
    let block: DocumentBlock
    let index: Int
    let baseURL: URL
    let isNoting: Bool
    let readShare: Double
    let markedReadThrough: Bool
    let annotations: [Annotation]
    let fold: HeadingFold
    var finds: [TextSpan] = []
    var activeFind: TextSpan?
    var panGestures = true
    var narration = NarrationBlockAppearance.none
    var allowsNarrationTap = false

    var body: some View {
        switch block {
        case let .heading(level, title):
            SectionHeading(
                index: index,
                level: level,
                title: title,
                fold: fold,
                allowsNarrationTap: allowsNarrationTap
            )
            .headingEmphasis(readShare: readShare, narrationOpacity: narration.containerOpacity)
        case let .text(markdown):
            ArticleParagraph(
                blockMarkdown: markdown,
                blockIndex: index,
                articleFolderURL: baseURL,
                isNoting: isNoting,
                readShare: readShare,
                markedReadThrough: markedReadThrough,
                blockAnnotations: annotations,
                finds: finds,
                activeFind: activeFind,
                panGestures: panGestures,
                narration: narration,
                allowsNarrationTap: allowsNarrationTap
            )
        case let .image(alt, path):
            StandaloneImage(url: resolve(path), alt: alt)
        case let .video(path, poster):
            ArticleVideo(url: resolve(path), posterURL: poster.map(resolve))
        case let .interactive(url, selector):
            LiveCropView(url: resolve(url.absoluteString), selector: selector)
        }
    }

    private func resolve(_ path: String) -> URL {
        if let url = URL(string: path), url.scheme != nil {
            return url
        }
        return baseURL.appending(path: path)
    }
}

enum HeadingFold: Equatable {
    case none
    case open
    case closed(hidden: Int)
}

private struct SectionHeading: View {
    let index: Int
    let level: Int
    let title: String
    let fold: HeadingFold
    var allowsNarrationTap = false
    @Environment(ReaderCoordinator.self) private var reader

    var body: some View {
        HeadingView(level: level, title: title, fold: fold, pieceIndex: index)
            .overlay {
                if fold != .none {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture {
                            reader.send(.toggleSection(index))
                        }
                } else if allowsNarrationTap {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture {
                            if reader.canSeekOnNarrationTap() {
                                reader.seekNarration(toPiece: index, fraction: 0)
                            }
                        }
                }
            }
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = MarkedMarkdown.plainText(title, baseURL: nil)
                }
                if allowsNarrationTap {
                    Button("Listen from Here", systemImage: "play.fill") {
                        reader.seekNarration(toPiece: index, fraction: 0)
                    }
                }
            }
    }
}

struct HeadingView: View {
    let level: Int
    let title: String
    var fold = HeadingFold.none
    var pieceIndex: Int?
    @Environment(\.readerTextScale) private var textScale
    @AppStorage(ReaderAppearance.fontKey) private var readerFont = ReaderFont.system
    @ScaledMetric(relativeTo: .subheadline) private var chevronWidth: CGFloat = 18

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            InlineText(markdown: title, syntaxExtensions: [.math])
                .font(font)
                .frame(maxWidth: .infinity, alignment: .leading)
            if case let .closed(hidden) = fold, hidden > 0 {
                Text(hidden, format: .number)
                    .font(font)
                    .monospacedDigit()
                    .foregroundStyle(REEDColor.metaText)
                    .transition(.blurReplace)
            }
            if fold != .none {
                REEDDisclosureChevron(open: fold == .open, width: chevronWidth)
            }
        }
        .animation(.snappy(duration: 0.22), value: fold)
        .padding(.top, level <= 2 ? REEDSpacing.gap : 4)
        .contentShape(.rect)
    }

    private var font: Font {
        readerFont.font(Self.textStyle(for: level), scale: textScale).bold()
    }

    static func textStyle(for level: Int) -> Font.TextStyle {
        switch level {
        case 1: .title
        case 2: .title2
        case 3: .title3
        default: .headline
        }
    }
}

struct LeadImage: View {
    let url: URL

    var body: some View {
        FileImage(url: url, contentMode: .fill)
            .frame(maxWidth: .infinity, minHeight: 180, maxHeight: 260)
        .clipShape(.rect(cornerRadius: REEDRadius.tile, style: .continuous))
    }
}

extension EnvironmentValues {
    @Entry var plateTextWidth: CGFloat?
}

private struct ArticleParagraph: View {
    @Environment(ReaderCoordinator.self) private var reader
    let blockMarkdown: String
    let blockIndex: Int
    let articleFolderURL: URL
    let isNoting: Bool
    let readShare: Double
    let markedReadThrough: Bool
    let blockAnnotations: [Annotation]
    var finds: [TextSpan] = []
    var activeFind: TextSpan?
    var panGestures = true
    var narration = NarrationBlockAppearance.none
    var allowsNarrationTap = false
    @Environment(\.plateTextWidth) private var textWidth
    @AppStorage(ReaderAppearance.wordStartsKey) private var boldsWordStarts = false
    @AppStorage(AIHandoff.providerKey) private var aiProvider = AIProvider.chatgpt

    var body: some View {
        let activeCursor = narration.activeCursor
        let activeSegment = narration.activeSegment

        PlateView(
            blockIndex: blockIndex,
            isNoting: isNoting,
            annotations: blockAnnotations,
            target: { reader.target(blockIndex, text: MarkedMarkdown.plainText(blockMarkdown, baseURL: articleFolderURL)) },
            send: { reader.send(.plate($0)) },
            readShare: readShare,
            markedReadThrough: markedReadThrough,
            readThrough: { reader.send(.readThrough($0)) },
            panGestures: panGestures,
            narrationOpacity: narration.containerOpacity,
            onNarrationTap: allowsNarrationTap && !isNoting
                ? { fraction in
                    guard reader.canSeekOnNarrationTap() else {
                        return
                    }
                    reader.seekNarration(toPiece: blockIndex, fraction: fraction)
                }
                : nil
        ) {
            StructuredText(
                blockMarkdown,
                parser: MarkedMarkdown(
                    baseURL: articleFolderURL,
                    marks: marks,
                    width: textWidth,
                    boldsWordStarts: boldsWordStarts,
                    finds: finds,
                    activeFind: activeFind,
                    narrationCursor: activeCursor,
                    narrationSegment: activeSegment
                )
            )
            .plateText()
            .environment(\.textualSelectionMenu, selectionMenu)
            .sensoryFeedback(.impact(weight: .light), trigger: marks)
        }
    }

    private var selectionMenu: TextSelectionMenu {
        let coordinator = reader
        let pieceIndex = blockIndex
        let annotations = blockAnnotations
        let markdown = blockMarkdown
        let folderURL = articleFolderURL
        let provider = aiProvider

        return TextSelectionMenu(
            key: [
                AnyHashable(coordinator.materialID),
                AnyHashable(pieceIndex),
                AnyHashable(annotations),
                AnyHashable(provider),
            ]
        ) { selected in
            var menuItems: [UIMenuElement] = []

            if !selected.text.isEmpty {
                let renderedText = MarkedMarkdown.plainText(markdown, baseURL: folderURL)
                let annotationTarget = coordinator.target(pieceIndex, text: renderedText, quote: selected.text)

                menuItems += annotationCommands(annotations, at: annotationTarget).map { command in
                    UIAction(title: command.title, image: UIImage(systemName: command.systemImage)) { _ in
                        coordinator.send(.mark(command, annotationTarget))
                    }
                }
                menuItems.append(
                    UIAction(
                        title: "Ask \(provider.displayName)",
                        image: UIImage(systemName: "bubble.left.and.text.bubble.right")
                    ) { _ in
                        coordinator.send(.ask(selected.text, piece: pieceIndex))
                    }
                )
                menuItems.append(
                    UIAction(title: "Copy as Prompt", image: UIImage(systemName: "text.quote")) { _ in
                        coordinator.send(.copyPrompt(selected.text, piece: pieceIndex))
                    }
                )
            }

            if !selected.images.isEmpty {
                let saveTitle = selected.images.count == 1
                    ? "Save Picture to Photos"
                    : "Save \(selected.images.count) Pictures to Photos"
                menuItems.append(
                    UIAction(title: saveTitle, image: UIImage(systemName: "square.and.arrow.down")) { _ in
                        for selectedImage in selected.images {
                            UIImageWriteToSavedPhotosAlbum(selectedImage, nil, nil, nil)
                        }
                    }
                )
            }

            return menuItems
        }
    }

    private var marks: [QuoteMark] {
        blockAnnotations.flatMap(\.marks)
    }
}

private struct StandaloneImage: View {
    let url: URL
    let alt: String

    var body: some View {
        FileImage(url: url, contentMode: .fit) { isLoading in
            if isLoading {
                REEDLoadingView()
                    .frame(height: REEDMetrics.embedHeight)
                    .reedSurface(.plate(cornerRadius: REEDRadius.plate))
            } else {
                REEDStateMessage(
                    alt.isEmpty ? "Image Unavailable" : alt,
                    systemImage: "photo",
                    placement: .embedded
                )
                .reedSurface(.plate(cornerRadius: REEDRadius.plate))
            }
        }
        .clipShape(.rect(cornerRadius: REEDRadius.plate, style: .continuous))
        .opensMedia(url)
    }
}

struct ArticleVideo: View {
    let url: URL
    var posterURL: URL?
    @State private var isPlaying = false
    @State private var poster = Poster.loading

    private enum Poster {
        case loading
        case frame(UIImage)
        case none
    }

    var body: some View {
        Group {
            if isPlaying {
                InlineVideoPlayer(url: url)
                    .aspectRatio(16 / 9, contentMode: .fit)
            } else {
                preview
            }
        }
        .clipShape(.rect(cornerRadius: REEDRadius.plate, style: .continuous))
        .reedSurface(.plate(cornerRadius: REEDRadius.plate))
    }

    private var preview: some View {
        Button {
            isPlaying = true
        } label: {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    posterView
                }
                .overlay {
                    if case .loading = poster, posterURL == nil {
                        EmptyView()
                    } else {
                        Image(systemName: "play.fill")
                            .font(.title)
                            .foregroundStyle(.white)
                            .padding(18)
                            .glassEffect(.regular, in: .circle)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .task(id: url) {
            guard posterURL == nil else {
                poster = .none
                return
            }
            guard url.isFileURL else {
                poster = .none
                return
            }
            poster = await Self.firstFrame(of: url).map(Poster.frame) ?? .none
        }
    }

    @ViewBuilder
    private var posterView: some View {
        if let posterURL, posterURL.isFileURL {
            FileImage(url: posterURL, contentMode: .fill)
        } else {
            switch poster {
            case .loading:
                REEDLoadingView()
            case let .frame(frame):
                Image(uiImage: frame).resizable().scaledToFit()
            case .none:
                EmptyView()
            }
        }
    }

    @concurrent
    private static func firstFrame(of url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        guard let (image, _) = try? await generator.image(at: .zero) else {
            return nil
        }
        return UIImage(cgImage: image)
    }
}

private struct InlineVideoPlayer: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let player = AVPlayer(url: url)
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        player.play()
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player?.pause()
        controller.player = nil
    }
}

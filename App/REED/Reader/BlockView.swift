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

extension View {
    @ViewBuilder
    func grayed(_ readShare: Double) -> some View {
        if readShare > 0 && readShare < 1 {
            let clamped = min(max(readShare, 0), 1)
            mask {
                LinearGradient(
                    stops: [
                        Gradient.Stop(color: .black.opacity(REEDColor.readOpacity), location: 0),
                        Gradient.Stop(color: .black.opacity(REEDColor.readOpacity), location: clamped),
                        Gradient.Stop(color: .black, location: clamped),
                        Gradient.Stop(color: .black, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .transaction(value: clamped) { $0.animation = nil }
            }
        } else {
            opacity(readShare >= 1 ? REEDColor.readOpacity : 1)
        }
    }
    @ViewBuilder
    func headingEmphasis(readShare: Double, narrationOpacity: Double?) -> some View {
        if let narrationOpacity {
            opacity(narrationOpacity)
        } else {
            grayed(readShare)
        }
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

struct HeadingFrameReporter: Sendable {
    let isActive: Bool
    let report: @MainActor @Sendable (Int, CGRect) -> Void
}

private struct HeadingFrameReporterKey: EnvironmentKey {
    static let defaultValue: HeadingFrameReporter? = nil
}

extension EnvironmentValues {
    var headingFrameReporter: HeadingFrameReporter? {
        get {
            self[HeadingFrameReporterKey.self]
        }
        set {
            self[HeadingFrameReporterKey.self] = newValue
        }
    }
}

struct HeadingView: View {
    let level: Int
    let title: String
    var fold = HeadingFold.none
    var pieceIndex: Int?
    @Environment(\.headingFrameReporter) private var headingFrameReporter
    @Environment(\.readerTextScale) private var textScale
    @AppStorage(ReaderAppearance.fontKey) private var readerFont = ReaderFont.system
    @ScaledMetric(relativeTo: .subheadline) private var chevronWidth: CGFloat = 18

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            InlineText(markdown: title, syntaxExtensions: [.math])
                .font(font)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay {
                    if let headingFrameReporter, headingFrameReporter.isActive, let pieceIndex {
                        Color.clear
                            .onGeometryChange(for: CGRect.self) { proxy in
                                proxy.frame(in: .global)
                            } action: { frame in
                                headingFrameReporter.report(pieceIndex, frame)
                            }
                            .allowsHitTesting(false)
                    }
                }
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

private struct ParagraphRenderKey: Hashable {
    let marks: [QuoteMark]
    let width: CGFloat?
    let boldsWordStarts: Bool
    let finds: [TextSpan]
    let activeFind: TextSpan?
    let narrationPiece: Int?
    let narrationWordIndex: Int?
    let narrationFraction: Double?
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
            .id(
                ParagraphRenderKey(
                    marks: marks,
                    width: textWidth,
                    boldsWordStarts: boldsWordStarts,
                    finds: finds,
                    activeFind: activeFind,
                    narrationPiece: activeCursor?.piece,
                    narrationWordIndex: activeCursor?.wordIndex,
                    narrationFraction: activeCursor?.segmentFraction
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

struct PlateView<Content: View>: View {
    let blockIndex: Int
    let isNoting: Bool
    let annotations: [Annotation]
    let target: () -> AnnotationTarget
    let send: (PlateAction) -> Void
    var readShare: Double = 0
    var markedReadThrough = false
    var readThrough: ((Int?) -> Void)?
    var panGestures = true
    var narrationOpacity: Double?
    var onNarrationTap: ((Double) -> Void)?
    @ViewBuilder let content: () -> Content
    @Environment(LibraryModel.self) private var library
    @State private var drag: CGFloat = 0
    @State private var size = CGSize.zero
    @State private var side: Bool?

    private var noting: Bool {
        isNoting
    }

    private var open: Bool {
        side ?? noting
    }

    private var noteWidth: CGFloat {
        size.width * 0.58
    }

    private var offset: CGFloat {
        (open ? -noteWidth : 0) + drag
    }

    private var slide: Animation {
        Animation.spring(duration: 0.35, bounce: 0.2)
    }

    private let commit: CGFloat = 96
    private let pullGap: CGFloat = 8

    var body: some View {
        ZStack(alignment: .trailing) {
            readButton

            if open || offset < 0 {
                MarginNote(
                    saved: paragraphNote,
                    active: noting && drag == 0,
                    save: { text in
                        let change = LibraryChange.note(text, target())
                        Task { await library.apply(change) }
                    }
                )
                .frame(width: max(noteWidth - REEDSpacing.gap, 0), height: size.height)
                .opacity(offset < 0 ? 1 : 0)
                .allowsHitTesting(noting)
            }

            plate
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .offset(x: offset)
                .gesture(
                    HorizontalPan(
                        starts: { panGestures && (open ? $0 > 0 : $0 < 0 || readThrough != nil) },
                        changed: dragged,
                        ended: released
                    )
                )
        }
        .animation(slide, value: open)
        .onChange(of: noting) {
            side = nil
        }
    }

    private var readButton: some View {
        let pull = max(offset, 0)
        return REEDColor.accent
            .overlay {
                VStack(spacing: 3) {
                    Image(systemName: markedReadThrough ? "arrow.uturn.backward" : "checkmark")
                        .font(.body.weight(.semibold))
                    Text(markedReadThrough ? "Unmark" : "Read to Here")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(REEDColor.onAccent)
                .fixedSize()
                .opacity(min(pull / 60, 1))
                .scaleEffect(pull >= commit ? 1.06 : 1)
                .animation(.snappy, value: pull >= commit)
            }
            .frame(width: max(pull - pullGap, 0), height: size.height)
            .clipShape(.rect(cornerRadius: REEDRadius.plate, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(pull > 0 ? 1 : 0)
            .allowsHitTesting(false)
            .sensoryFeedback(.impact(weight: .medium), trigger: pull >= commit) { _, taken in taken }
    }

    private func dragged(_ translation: CGFloat) {
        if open {
            drag = min(max(translation, 0), noteWidth)
        } else if translation < 0 {
            drag = max(translation, -noteWidth - 20)
        } else {
            drag = translation < commit ? translation : commit + (translation - commit) * 0.35
        }
    }

    private func released(_ translation: CGFloat, _ velocity: CGFloat) {
        let thrown = translation + velocity * 0.2
        withAnimation(slide) {
            drag = 0
            if open, thrown > noteWidth / 2 {
                side = false
                send(.done)
            } else if !open, thrown < -noteWidth / 2 {
                side = true
                send(.note(blockIndex))
            } else if !open, thrown > commit {
                readThrough?(markedReadThrough ? nil : blockIndex)
            }
        }
    }

    private var plate: some View {
        content()
            .padding(REEDMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .headingEmphasis(readShare: readShare, narrationOpacity: narrationOpacity)
            .reedSurface(.plate(cornerRadius: REEDRadius.plate))
            .overlay(alignment: .topTrailing) { noteMark }
            .contentShape(.interaction, .rect(cornerRadius: REEDRadius.plate, style: .continuous))
            .highPriorityGesture(
                TapGesture().onEnded {
                    side = false
                    send(.done)
                },
                isEnabled: open
            )
            .simultaneousGesture(
                SpatialTapGesture().onEnded { tapValue in
                    let height = max(size.height, 1)
                    let fraction = min(max(Double(tapValue.location.y / height), 0), 1)
                    onNarrationTap?(fraction)
                },
                isEnabled: !open && onNarrationTap != nil
            )
            .sensoryFeedback(.selection, trigger: markedReadThrough)
    }

    @ViewBuilder
    private var noteMark: some View {
        if !paragraphNote.isEmpty, offset == 0 {
            Capsule()
                .fill(.tint)
                .frame(width: 4, height: noteMarkHeight)
                .padding(.top, REEDMetrics.cardPadding + 2)
                .offset(x: 2)
        }
    }

    private var noteMarkHeight: CGFloat {
        let estimatedLines = max(
            paragraphNote.split(separator: "\n", omittingEmptySubsequences: false).count,
            (paragraphNote.count + 27) / 28
        )
        let estimatedHeight = CGFloat(estimatedLines) * 22
        let maxHeight = max(size.height - 2 * REEDMetrics.cardPadding - 4, 22)
        return min(max(estimatedHeight, 22), maxHeight)
    }

    private var paragraphNote: String {
        annotations.first { !$0.note.isEmpty }?.note ?? ""
    }
}

struct NoteEdit: Equatable {
    private(set) var saved: String
    private(set) var draft: String
    private(set) var isEditing = false

    init(saved: String) {
        self.saved = saved
        self.draft = saved
    }

    mutating func begin() {
        isEditing = true
    }

    mutating func type(_ text: String) {
        draft = text
    }

    mutating func arrived(_ note: String) {
        guard !isEditing || draft == saved else {
            return
        }
        saved = note
        draft = note
    }

    mutating func finish() -> String? {
        isEditing = false
        guard draft != saved else {
            return nil
        }
        saved = draft
        return saved
    }

    mutating func abandon() -> String? {
        guard isEditing else {
            return nil
        }
        return finish()
    }
}

private struct MarginNote: View {
    let saved: String
    let active: Bool
    let save: (String) -> Void
    @State private var note = NoteEdit(saved: "")
    @State private var overflow = Overflow()
    @State private var room: CGFloat = 0
    @FocusState private var focused: Bool
    @AppStorage(ReaderAppearance.fontKey) private var readerFont = ReaderFont.system

    var body: some View {
        Group {
            if active {
                ScrollView {
                    TextField("Note", text: draftBinding, axis: .vertical)
                        .focused($focused)
                        .onAppear { focused = saved.isEmpty }
                        .modifier(NoteLayout(font: readerFont.font(.callout)))
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: Overflow.self) { geometry in
                    Overflow(
                        above: geometry.contentOffset.y > 1,
                        below: geometry.contentOffset.y + geometry.containerSize.height < geometry.contentSize.height - 1
                    )
                } action: { _, new in overflow = new }
            } else {
                Text(note.draft.isEmpty ? "Note" : note.draft)
                    .foregroundStyle(note.draft.isEmpty ? .tertiary : .primary)
                    .modifier(NoteLayout(font: readerFont.font(.callout)))
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        overflow = Overflow(below: height > room + 1)
                    }
                    .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                    .clipped()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
        .mask(fade)
        .onAppear {
            note = NoteEdit(saved: saved)
            if active {
                note.begin()
            }
        }
        .onChange(of: saved) { note.arrived(saved) }
        .onChange(of: active) {
            guard active else {
                focused = false
                if let finishedNote = note.finish() {
                    save(finishedNote)
                }
                return
            }
            note.begin()
        }
        .onDisappear {
            if let abandonedNote = note.abandon() {
                save(abandonedNote)
            }
        }
    }

    private var draftBinding: Binding<String> {
        Binding(get: { note.draft }, set: { note.type($0) })
    }

    private var fade: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: overflow.above ? 20 : 0)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: overflow.below ? 20 : 0)
        }
    }

    private struct NoteLayout: ViewModifier {
        let font: Font

        func body(content: Content) -> some View {
            content
                .font(font)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, REEDMetrics.cardPadding)
        }
    }

    private struct Overflow: Equatable {
        var above = false
        var below = false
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

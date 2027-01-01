import REEDCore
import REEDDesignSystem
import SwiftUI

private struct AdvanceToNextItemKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (String) -> Void)? = nil
}

private struct PreloadNextItemKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (String) -> Void)? = nil
}

extension EnvironmentValues {
    var advanceToNextItem: (@MainActor @Sendable (String) -> Void)? {
        get {
            self[AdvanceToNextItemKey.self]
        }
        set {
            self[AdvanceToNextItemKey.self] = newValue
        }
    }

    var preloadNextItem: (@MainActor @Sendable (String) -> Void)? {
        get {
            self[PreloadNextItemKey.self]
        }
        set {
            self[PreloadNextItemKey.self] = newValue
        }
    }
}

private struct TransitionLayer: Identifiable {
    let id: UUID
    let itemID: String
    let target: ReadingPosition?
    let content: ArticleText
    var smoothResumePiece: Int?
}

struct ItemScreen: View {
    let itemID: String
    let target: ReadingPosition?
    @Environment(LibraryModel.self) private var library
    @AppStorage(ReaderAppearance.lineKey) private var showsLine = false
    @State private var activeLayer: TransitionLayer
    @State private var preloadedNext: (id: String, content: ArticleText, resumePiece: Int?)?
    @State private var preloadTask: Task<Void, Never>?
    @State private var upcomingContent: ArticleText?
    @State private var upcomingItemID: String?
    @State private var upcomingResumePiece: Int?
    @State private var transitionGeneration = 0
    @State private var transitionTask: Task<Void, Never>?

    init(itemID: String, target: ReadingPosition?) {
        self.itemID = itemID
        self.target = target
        _activeLayer = State(
            initialValue: TransitionLayer(
                id: UUID(),
                itemID: itemID,
                target: target,
                content: .loading
            )
        )
    }

    private var activeItemID: String {
        activeLayer.itemID
    }

    private var upcomingReader: ReaderCoordinator? {
        if case let .article(reader, _) = upcomingContent {
            return reader
        }
        return nil
    }

    var body: some View {
        layerView(for: activeLayer)
            .environment(\.advanceToNextItem) { nextID in
                advance(to: nextID)
            }
            .environment(\.preloadNextItem) { nextID in
                preload(nextID)
            }
            .onChange(of: itemID) { _, nextID in
                transitionTask?.cancel()
                preloadTask?.cancel()
                preloadedNext = nil
                upcomingContent = nil
                upcomingItemID = nil
                upcomingResumePiece = nil
                activeLayer = TransitionLayer(
                    id: UUID(),
                    itemID: nextID,
                    target: target,
                    content: .loading
                )
            }
            .onChange(of: target) { _, nextTarget in
                activeLayer = TransitionLayer(
                    id: activeLayer.id,
                    itemID: activeLayer.itemID,
                    target: nextTarget,
                    content: activeLayer.content
                )
            }
            .onDisappear {
                transitionTask?.cancel()
                preloadTask?.cancel()
                preloadedNext = nil
                upcomingContent = nil
                upcomingItemID = nil
                upcomingResumePiece = nil
            }
            .task(id: activeItemID) {
                library.apply(.open(itemID: activeItemID))
            }
            #if DEBUG && targetEnvironment(simulator)
            .task {
                guard ProcessInfo.processInfo.environment["REED_UI_QA_ROUTE"] == "reader-next" else {
                    return
                }
                try? await Task.sleep(for: .milliseconds(1600))
                let current = activeItemID
                if let nextItem = library.queries.continueItems(library.progress).first(where: { $0.id != current })
                    ?? library.queries.allItems.first(where: { $0.id != current && $0.kind == .article }) {
                    advance(to: nextItem.id)
                }
            }
            #endif
    }

    @ViewBuilder
    private func layerView(for layer: TransitionLayer) -> some View {
        if let libraryItem = library.queries.item(layer.itemID) {
            if libraryItem.kind == .link || libraryItem.kind == .hub {
                LinkScreen(itemID: layer.itemID)
            } else {
                ArticleOpener(
                    itemID: layer.itemID,
                    target: layer.target,
                    preloaded: layer.content,
                    upcomingArticle: upcomingReader,
                    smoothResumePiece: layer.smoothResumePiece,
                    onFinishAdvance: finishAdvance
                )
                .id(layer.id)
            }
        } else {
            REEDStateMessage("This item is no longer in the library", systemImage: "questionmark.folder")
        }
    }

    private func preload(_ nextID: String) {
        guard nextID != activeItemID, preloadedNext?.id != nextID else {
            return
        }
        preloadTask?.cancel()
        preloadTask = Task { @MainActor in
            let loaded = await ArticleOpener.loadWithResume(
                itemID: nextID,
                target: nil,
                showsLine: showsLine,
                library: library,
                startsAtTop: true
            )
            guard !Task.isCancelled, activeItemID != nextID else {
                return
            }
            preloadedNext = (nextID, loaded.content, loaded.resumePiece)
        }
    }

    private func advance(to nextID: String) {
        transitionTask?.cancel()
        if let cached = preloadedNext, cached.id == nextID {
            preloadedNext = nil
            presentUpcoming(id: nextID, content: cached.content, resumePiece: cached.resumePiece)
            return
        }
        transitionTask = Task { @MainActor in
            let loaded = await ArticleOpener.loadWithResume(
                itemID: nextID,
                target: nil,
                showsLine: showsLine,
                library: library,
                startsAtTop: true
            )
            guard !Task.isCancelled else {
                return
            }
            presentUpcoming(id: nextID, content: loaded.content, resumePiece: loaded.resumePiece)
        }
    }

    private func presentUpcoming(id nextID: String, content nextContent: ArticleText, resumePiece: Int?) {
        transitionGeneration &+= 1
        if case .article = nextContent {
            upcomingItemID = nextID
            upcomingContent = nextContent
            upcomingResumePiece = resumePiece
        } else {
            activeLayer = TransitionLayer(
                id: UUID(),
                itemID: nextID,
                target: nil,
                content: nextContent,
                smoothResumePiece: nil
            )
        }
    }

    private func finishAdvance() {
        guard let nextID = upcomingItemID, let nextContent = upcomingContent else {
            return
        }
        let resumePiece = upcomingResumePiece
        var swapTransaction = Transaction()
        swapTransaction.disablesAnimations = true
        withTransaction(swapTransaction) {
            upcomingContent = nil
            upcomingItemID = nil
            upcomingResumePiece = nil
            activeLayer = TransitionLayer(
                id: UUID(),
                itemID: nextID,
                target: nil,
                content: nextContent,
                smoothResumePiece: resumePiece
            )
        }
    }
}

private struct LinkScreen: View {
    let itemID: String
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(LibraryDialogs.self) private var dialogs
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.openURL) private var openURL
    @State private var hasAutoOpened = false

    private var item: LibraryItem? {
        library.queries.item(itemID)
    }

    private var original: Original? {
        item.flatMap { library.original(of: itemID, page: $0.originalURL) }
    }

    private var job: ImportJob? {
        imports.job(of: itemID)
    }

    var body: some View {
        REEDStateMessage(
            job?.primaryAction != nil ? "Couldn’t Prepare Link" : "Link",
            systemImage: job?.symbol ?? "link"
        ) {
            if let job {
                JobStatus(phase: job.phase)
            } else if original != nil {
                Text("This link is not formatted for reading yet.")
            } else {
                Text("This link has no saved address or file.")
            }
        } actions: {
            if let job, let action = job.primaryAction {
                Button(action.title, systemImage: action.symbol) {
                    job.performPrimaryAction(imports: imports, navigation: navigation)
                }
                .reedSystemButton(prominent: true)
            } else if job == nil, item?.kind == .link, let original {
                Button("Format for Reading", systemImage: "doc.text") {
                    format(original)
                }
                .reedSystemButton(prominent: true)
            }

            if let original {
                Button("Open Original", systemImage: "arrow.up.right") {
                    open(original)
                }
                .reedSystemButton()
            } else if job == nil {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    dialogs.send(.confirmDelete(itemIDs: [itemID]))
                }
                .reedSystemButton()
                .tint(REEDColor.destructive)
            }
        }
        .task {
            guard !hasAutoOpened, job == nil, let original else {
                return
            }
            hasAutoOpened = true
            open(original)
        }
    }

    private func format(_ original: Original) {
        switch original {
        case let .web(destinationURL):
            imports.send(.submit(.link(destinationURL), id: UUID()))
        case let .file(fileURL):
            imports.send(.submit(.file(fileURL), id: UUID()))
        }
    }

    private func open(_ original: Original) {
        switch original {
        case let .web(destinationURL):
            openURL(destinationURL)
        case let .file(fileURL):
            Task {
                await library.preview(fileURL)
            }
        }
    }
}

private enum ArticleText {
    case loading
    case article(ReaderCoordinator, sourceURL: URL?)
    case video(VideoCoordinator)
    case failed(UserFacingIssue)
}

private struct LoadKey: Equatable {
    let digest: String?
    let attempt: Int
}

private struct ArticleOpener: View {
    let itemID: String
    let target: ReadingPosition?
    var preloaded: ArticleText = .loading
    var ownsChrome = true
    var upcomingArticle: ReaderCoordinator?
    var smoothResumePiece: Int?
    var onFinishAdvance: (() -> Void)?
    @Environment(LibraryModel.self) private var library
    @State private var loadedContent = ArticleText.loading
    @State private var retryToken = 0
    @AppStorage(ReaderAppearance.lineKey) private var showsLine = false

    private var displayedContent: ArticleText {
        if case .loading = loadedContent {
            return preloaded
        }
        return loadedContent
    }

    var body: some View {
        Group {
            switch displayedContent {
            case .loading:
                REEDLoadingView()
            case let .failed(issue):
                REEDStateMessage(
                    "Couldn’t Open Item",
                    systemImage: "exclamationmark.triangle",
                    message: issue.summary
                ) {
                    Button("Retry", systemImage: "arrow.clockwise") {
                        retryToken += 1
                    }
                    .reedSystemButton(prominent: true)
                }
            case let .article(reader, sourceURL):
                MaterialReader(
                    reader: reader,
                    sourceURL: sourceURL,
                    ownsChrome: ownsChrome,
                    upcomingArticle: upcomingArticle,
                    smoothResumePiece: smoothResumePiece,
                    onFinishAdvance: onFinishAdvance
                )
            case let .video(video):
                VideoReaderView(video: video)
            }
        }
        .task(id: LoadKey(digest: library.queries.item(itemID)?.textDigest, attempt: retryToken)) {
            if retryToken == 0, case .article = preloaded {
                loadedContent = preloaded
                return
            }
            if retryToken == 0, case .video = preloaded {
                loadedContent = preloaded
                return
            }
            loadedContent = .loading
            let nextContent = await Self.load(
                itemID: itemID,
                target: target,
                showsLine: showsLine,
                library: library
            )
            guard !Task.isCancelled else {
                return
            }
            loadedContent = nextContent
        }
    }

    @MainActor
    static func loadWithResume(
        itemID: String,
        target: ReadingPosition?,
        showsLine: Bool,
        library: LibraryModel,
        startsAtTop: Bool = false
    ) async -> (content: ArticleText, resumePiece: Int?) {
        let signpostInterval = Signposts.library.beginInterval("Open material")
        defer {
            Signposts.library.endInterval("Open material", signpostInterval)
        }
        do {
            return try await openWithResume(
                itemID: itemID,
                target: target,
                showsLine: showsLine,
                library: library,
                startsAtTop: startsAtTop
            )
        } catch is CancellationError {
            return (.loading, nil)
        } catch {
            return (.failed(UserFacingIssue.from(error: error, retryAction: .articleLoad)), nil)
        }
    }

    @MainActor
    static func load(
        itemID: String,
        target: ReadingPosition?,
        showsLine: Bool,
        library: LibraryModel,
        startsAtTop: Bool = false
    ) async -> ArticleText {
        await loadWithResume(
            itemID: itemID,
            target: target,
            showsLine: showsLine,
            library: library,
            startsAtTop: startsAtTop
        ).content
    }

    private static func openWithResume(
        itemID: String,
        target: ReadingPosition?,
        showsLine: Bool,
        library: LibraryModel,
        startsAtTop: Bool = false
    ) async throws -> (content: ArticleText, resumePiece: Int?) {
        let package = try await library.article(itemID)
        let document = package.material.kind == .video ? nil : await Self.document(of: package)
        let opening = library.opening(
            itemID,
            at: target,
            textCount: document?.blocks.count,
            showsLine: showsLine
        )
        guard let document else {
            return (
                .video(VideoCoordinator(package: package, library: library, startSeconds: opening.destination?.videoSeconds ?? 0)),
                nil
            )
        }

        guard let baseURL = library.articleFolder(itemID) else {
            throw LibraryError.cloudFolderMissing
        }

        let displayTitle = library.queries.item(itemID)?.title ?? package.material.title
        let resumePiece = opening.destination?.pieceIndex ?? opening.resume?.pieceIndex
        let reader = ReaderCoordinator(
            document: document,
            materialID: itemID,
            title: displayTitle,
            source: library.queries.item(itemID)?.source,
            baseURL: baseURL,
            kind: package.material.kind,
            place: startsAtTop ? nil : opening.resume?.pieceIndex,
            opening: startsAtTop ? nil : opening.destination?.pieceIndex,
            showsLine: showsLine,
            library: library,
            plainText: { MarkedMarkdown.plainText($0, baseURL: baseURL) }
        )

        return (.article(reader, sourceURL: package.material.sourceURL), resumePiece)
    }

    @concurrent
    private static func document(of package: ImportPackage) async -> ReaderDocument {
        ReaderDocument(
            markdown: ArticleBody.readingMarkdown(body: package.body, blocks: package.blocks),
            title: package.material.title
        )
    }
}

struct MaterialHeader: View {
    let title: String
    let source: SourceRef?
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.readerTextScale) private var textScale
    @AppStorage(ReaderAppearance.fontKey) private var readerFont = ReaderFont.system

    var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            if let source {
                Button(source.name) {
                    navigation.open(.source(source.id))
                }
                .font(REEDTypography.meta)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
            }

            Text(title)
                .font(readerFont.font(.largeTitle, scale: textScale).bold())
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = title
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

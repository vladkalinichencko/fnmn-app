import REEDCore
import REEDDesignSystem
import SwiftUI

private struct AdvanceToNextItemKey: EnvironmentKey {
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
}

private struct TransitionLayer: Identifiable {
    let id: UUID
    let itemID: String
    let target: ReadingPosition?
    let content: ArticleText
    var offsetY: CGFloat = 0
    var scale: CGFloat = 1
    var opacity: Double = 1
    var cornerRadius: CGFloat = 0
    var elevation: CGFloat = 0
    var isElevated = false
    var ownsChrome = true
}

struct ItemScreen: View {
    let itemID: String
    let target: ReadingPosition?
    @Environment(LibraryModel.self) private var library
    @AppStorage(ReaderAppearance.lineKey) private var showsLine = false
    @AppStorage(ReaderAppearance.backgroundKey) private var background = ReaderBackground.plain
    @State private var layers: [TransitionLayer]
    @State private var containerHeight: CGFloat = 800
    @State private var transitionGeneration = 0
    @State private var transitionTask: Task<Void, Never>?

    init(itemID: String, target: ReadingPosition?) {
        self.itemID = itemID
        self.target = target
        _layers = State(
            initialValue: [
                TransitionLayer(
                    id: UUID(),
                    itemID: itemID,
                    target: target,
                    content: .loading
                )
            ]
        )
    }

    private var activeItemID: String {
        layers.last?.itemID ?? itemID
    }

    var body: some View {
        ZStack {
            ForEach(Array(layers.enumerated()), id: \.element.id) { index, layer in
                layerView(for: layer)
                    .reedTransitionCard(
                        isElevated: layer.isElevated,
                        cornerRadius: layer.cornerRadius,
                        canvas: background.canvas,
                        elevation: layer.elevation
                    )
                    .scaleEffect(layer.scale)
                    .offset(y: layer.offsetY)
                    .opacity(layer.opacity)
                    .allowsHitTesting(index == layers.count - 1)
                    .zIndex(Double(index))
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            if height > 0 {
                containerHeight = height
            }
        }
        .environment(\.advanceToNextItem) { nextID in
            advance(to: nextID)
        }
        .onChange(of: itemID) { _, nextID in
            transitionTask?.cancel()
            layers = [
                TransitionLayer(
                    id: UUID(),
                    itemID: nextID,
                    target: target,
                    content: .loading
                )
            ]
        }
        .onChange(of: target) { _, nextTarget in
            guard !layers.isEmpty else {
                return
            }
            let lastIndex = layers.count - 1
            layers[lastIndex] = TransitionLayer(
                id: layers[lastIndex].id,
                itemID: layers[lastIndex].itemID,
                target: nextTarget,
                content: layers[lastIndex].content
            )
        }
        .onDisappear {
            transitionTask?.cancel()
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
                    ownsChrome: layer.ownsChrome
                )
            }
        } else {
            REEDStateMessage("This item is no longer in the library", systemImage: "questionmark.folder")
        }
    }

    private func advance(to nextID: String) {
        transitionTask?.cancel()
        transitionTask = Task { @MainActor in
            let nextContent = await ArticleOpener.load(
                itemID: nextID,
                target: nil,
                showsLine: showsLine,
                library: library
            )
            guard !Task.isCancelled, let outgoingIndex = layers.indices.last else {
                return
            }
            let expectedGeneration = transitionGeneration + 1
            let travelDistance = max(containerHeight, 640)
            let incomingID = UUID()
            let outgoingID = layers[outgoingIndex].id

            var setup = Transaction()
            setup.disablesAnimations = true
            withTransaction(setup) {
                transitionGeneration = expectedGeneration
                layers[outgoingIndex].ownsChrome = false
                layers[outgoingIndex].isElevated = true
                layers[outgoingIndex].elevation = 0.6
                layers.append(
                    TransitionLayer(
                        id: incomingID,
                        itemID: nextID,
                        target: nil,
                        content: nextContent,
                        offsetY: travelDistance,
                        scale: 0.94,
                        opacity: 1,
                        cornerRadius: REEDRadius.plate,
                        elevation: 1,
                        isElevated: true,
                        ownsChrome: true
                    )
                )
            }

            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled, transitionGeneration == expectedGeneration else {
                return
            }

            withAnimation(REEDMotion.pageRecede) {
                if let index = layers.firstIndex(where: { $0.id == outgoingID }) {
                    layers[index].offsetY = -28
                    layers[index].scale = 0.90
                    layers[index].opacity = 0.28
                    layers[index].cornerRadius = REEDRadius.plate
                }
            }
            withAnimation(REEDMotion.pageAdvanceSpring) {
                if let index = layers.firstIndex(where: { $0.id == incomingID }) {
                    layers[index].offsetY = 0
                    layers[index].scale = 1
                }
            }

            try? await Task.sleep(for: .seconds(REEDMotion.pageCornerSettleDelay))
            guard !Task.isCancelled, transitionGeneration == expectedGeneration else {
                return
            }

            withAnimation(REEDMotion.pageCornerSettle) {
                if let index = layers.firstIndex(where: { $0.id == incomingID }) {
                    layers[index].cornerRadius = 0
                    layers[index].elevation = 0
                }
            }

            try? await Task.sleep(for: .seconds(max(REEDMotion.pageTransitionTotal - REEDMotion.pageCornerSettleDelay, 0.2)))
            guard !Task.isCancelled, transitionGeneration == expectedGeneration else {
                return
            }

            var cleanup = Transaction()
            cleanup.disablesAnimations = true
            withTransaction(cleanup) {
                layers.removeAll { $0.id != incomingID }
                if let index = layers.firstIndex(where: { $0.id == incomingID }) {
                    layers[index].offsetY = 0
                    layers[index].scale = 1
                    layers[index].opacity = 1
                    layers[index].cornerRadius = 0
                    layers[index].elevation = 0
                    layers[index].isElevated = false
                    layers[index].ownsChrome = true
                }
            }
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
                MaterialReader(reader: reader, sourceURL: sourceURL, ownsChrome: ownsChrome)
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
    static func load(
        itemID: String,
        target: ReadingPosition?,
        showsLine: Bool,
        library: LibraryModel
    ) async -> ArticleText {
        let signpostInterval = Signposts.library.beginInterval("Open material")
        defer {
            Signposts.library.endInterval("Open material", signpostInterval)
        }
        do {
            return try await open(
                itemID: itemID,
                target: target,
                showsLine: showsLine,
                library: library
            )
        } catch is CancellationError {
            return .loading
        } catch {
            return .failed(UserFacingIssue.from(error: error, retryAction: .articleLoad))
        }
    }

    private static func open(
        itemID: String,
        target: ReadingPosition?,
        showsLine: Bool,
        library: LibraryModel
    ) async throws -> ArticleText {
        let package = try await library.article(itemID)
        let document = package.material.kind == .video ? nil : await Self.document(of: package)
        let opening = library.opening(
            itemID,
            at: target,
            textCount: document?.blocks.count,
            showsLine: showsLine
        )
        guard let document else {
            return .video(VideoCoordinator(package: package, library: library, startSeconds: opening.destination?.videoSeconds ?? 0))
        }

        guard let baseURL = library.articleFolder(itemID) else {
            throw LibraryError.cloudFolderMissing
        }

        let displayTitle = library.queries.item(itemID)?.title ?? package.material.title
        let reader = ReaderCoordinator(
            document: document,
            materialID: itemID,
            title: displayTitle,
            source: library.queries.item(itemID)?.source,
            baseURL: baseURL,
            kind: package.material.kind,
            place: opening.resume?.pieceIndex,
            opening: opening.destination?.pieceIndex,
            showsLine: showsLine,
            library: library,
            plainText: { MarkedMarkdown.plainText($0, baseURL: baseURL) }
        )

        return .article(reader, sourceURL: package.material.sourceURL)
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

import REEDCore
import REEDDesignSystem
import SwiftUI

struct ItemScreen: View {
    let itemID: String
    let target: ReadingPosition?
    @Environment(LibraryModel.self) private var library

    var body: some View {
        Group {
            if let libraryItem = library.queries.item(itemID) {
                if libraryItem.kind == .link || libraryItem.kind == .hub {
                    LinkScreen(itemID: itemID)
                } else {
                    ArticleOpener(itemID: itemID, target: target)
                }
            } else {
                ContentUnavailableView("This item is no longer in the library", systemImage: "questionmark.folder")
            }
        }
        .task {
            library.apply(.open(itemID: itemID))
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
        ContentUnavailableView {
            Label(
                job?.primaryAction != nil ? "Couldn’t Prepare Link" : "Link",
                systemImage: job?.symbol ?? "link"
            )
        } description: {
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
                .buttonStyle(.borderedProminent)
                .tint(REEDColor.accent)
                .foregroundStyle(REEDColor.onAccent)
            } else if job == nil, item?.kind == .link, let original {
                Button("Format for Reading", systemImage: "doc.text") {
                    format(original)
                }
                .buttonStyle(.borderedProminent)
                .tint(REEDColor.accent)
                .foregroundStyle(REEDColor.onAccent)
            }

            if let original {
                Button("Open Original", systemImage: "arrow.up.right") {
                    open(original)
                }
                .buttonStyle(.bordered)
            } else if job == nil {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    dialogs.send(.confirmDelete(itemIDs: [itemID]))
                }
                .buttonStyle(.bordered)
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
    @Environment(LibraryModel.self) private var library
    @State private var loadedContent = ArticleText.loading
    @State private var retryToken = 0
    @State private var copiedErrorDetails = false
    @AppStorage(ReaderAppearance.lineKey) private var showsLine = false

    var body: some View {
        Group {
            switch loadedContent {
            case .loading:
                REEDLoadingView()
            case let .failed(issue):
                ContentUnavailableView {
                    Label("Couldn’t Open Item", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(issue.summary)
                } actions: {
                    Button("Retry", systemImage: "arrow.clockwise") {
                        retryToken += 1
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(REEDColor.accent)

                    Button(
                        copiedErrorDetails ? "Copied Error Details" : "Copy Error Details",
                        systemImage: copiedErrorDetails ? "checkmark" : "doc.on.doc"
                    ) {
                        UIPasteboard.general.string = issue.developerReport
                        copiedErrorDetails = true
                    }
                    .buttonStyle(.bordered)
                }
            case let .article(reader, sourceURL):
                MaterialReader(reader: reader, sourceURL: sourceURL)
            case let .video(video):
                VideoReaderView(video: video)
            }
        }
        .task(id: LoadKey(digest: library.queries.item(itemID)?.textDigest, attempt: retryToken)) {
            loadedContent = .loading
            copiedErrorDetails = false
            let signpostInterval = Signposts.library.beginInterval("Open material")
            defer {
                Signposts.library.endInterval("Open material", signpostInterval)
            }

            do {
                let openedArticle = try await open()
                try Task.checkCancellation()
                loadedContent = openedArticle
            } catch is CancellationError {
            } catch {
                loadedContent = .failed(UserFacingIssue.from(error: error, retryAction: .articleLoad))
            }
        }
    }

    private func open() async throws -> ArticleText {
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
                .font(readerFont.font(.largeTitle).bold())
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = title
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

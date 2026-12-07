import REEDCore
import SwiftUI

struct ItemScreen: View {
    let itemID: String
    let startPiece: Int?
    var startSeconds: Double? = nil
    @Environment(LibraryModel.self) private var library

    var body: some View {
        Group {
            if let libraryEntry = library.snapshot.articles.first(where: { $0.material.id == itemID }) {
                if libraryEntry.material.kind == .link || libraryEntry.material.kind == .hub {
                    LinkScreen(itemID: itemID)
                } else {
                    ArticleOpener(
                        itemID: itemID,
                        startPiece: startPiece,
                        startSeconds: startSeconds
                    )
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
    @Environment(\.openURL) private var openURL
    @State private var hasAutoOpened = false

    var body: some View {
        ContentUnavailableView {
            Label("Link", systemImage: "link")
        } description: {
            Text("This item is a link to the web.")
        } actions: {
            if let item = library.queries.item(itemID),
               let original = library.original(of: itemID, page: item.originalURL) {
                Button("Open Original") {
                    open(original)
                }
            }
        }
        .task {
            guard !hasAutoOpened,
                  let item = library.queries.item(itemID),
                  let original = library.original(of: itemID, page: item.originalURL) else {
                return
            }
            hasAutoOpened = true
            open(original)
        }
    }

    private func open(_ original: Original) {
        switch original {
        case let .web(destinationURL):
            openURL(destinationURL)
        case let .file(fileURL):
            Task { await library.preview(fileURL) }
        }
    }
}

private enum ArticleText {
    case loading
    case article(ReaderCoordinator, sourceURL: URL?)
    case video(VideoCoordinator)
    case failed(String)
}

private struct ArticleOpener: View {
    let itemID: String
    let startPiece: Int?
    var startSeconds: Double?
    @Environment(LibraryModel.self) private var library
    @State private var loadedContent = ArticleText.loading
    @AppStorage(ReaderAppearance.lineKey) private var showsLine = false

    var body: some View {
        Group {
            switch loadedContent {
            case .loading:
                Loading()
            case let .failed(message):
                ContentUnavailableView("Couldn’t open this item", systemImage: "doc", description: Text(message))
            case let .article(reader, sourceURL):
                MaterialReader(reader: reader, sourceURL: sourceURL)
            case let .video(video):
                VideoReaderView(video: video)
            }
        }
        .task(id: library.snapshot.articles.first { $0.material.id == itemID }?.textDigest) {
            let signpostInterval = Signposts.library.beginInterval("Open material")
            defer { Signposts.library.endInterval("Open material", signpostInterval) }

            do {
                let openedArticle = try await open()
                try Task.checkCancellation()
                loadedContent = openedArticle
            } catch is CancellationError {
            } catch {
                loadedContent = .failed(error.localizedDescription)
            }
        }
    }

    private func open() async throws -> ArticleText {
        let package = try await library.article(itemID)
        guard package.material.kind != .video else {
            return .video(
                VideoCoordinator(
                    package: package,
                    library: library,
                    startSeconds: startSeconds
                )
            )
        }

        guard let baseURL = library.articleFolder(itemID) else {
            throw LibraryError.cloudFolderMissing
        }

        let document = await Self.document(of: package)
        let savedLinePiece = showsLine ? library.progress.lines[itemID]?.piece : nil
        let initialPiece = savedLinePiece ?? library.progress.openingPiece(
            of: itemID,
            place: library.position(of: itemID)?.pieceIndex,
            count: document.blocks.count
        )
        let displayTitle = library.queries.item(itemID)?.title ?? package.material.title
        let reader = ReaderCoordinator(
            document: document,
            materialID: itemID,
            title: displayTitle,
            source: library.snapshot.source(of: itemID),
            baseURL: baseURL,
            kind: package.material.kind,
            place: initialPiece,
            note: startPiece,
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
        VStack(alignment: .leading, spacing: 4) {
            if let source {
                Button(source.name) {
                    navigation.open(.source(source.id))
                }
                .font(.subheadline.weight(.semibold))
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

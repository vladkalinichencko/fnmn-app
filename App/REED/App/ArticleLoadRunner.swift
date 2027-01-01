import Foundation
import REEDCore

enum ArticleText {
    case loading
    case article(ReaderCoordinator, sourceURL: URL?)
    case video(VideoCoordinator)
    case failed(UserFacingIssue)
}

enum ArticleLoadRunner {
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

    @MainActor
    private static func openWithResume(
        itemID: String,
        target: ReadingPosition?,
        showsLine: Bool,
        library: LibraryModel,
        startsAtTop: Bool = false
    ) async throws -> (content: ArticleText, resumePiece: Int?) {
        let package = try await library.article(itemID)
        let document = package.material.kind == .video ? nil : await document(of: package)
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

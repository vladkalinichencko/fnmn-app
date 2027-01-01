import CorePrimitives
import Foundation
import REEDCore

@MainActor
final class LibraryOriginalsRunner {
    private let file: LibraryFile
    private let importer: LibraryImporter
    private var previewFence = EpochFence()

    init(file: LibraryFile, importer: LibraryImporter) {
        self.file = file
        self.importer = importer
    }

    func scanOriginals(in cloudFolder: URL?) async -> [String: URL]? {
        guard let originalsFolderURL = cloudFolder?.appending(path: "originals") else {
            return nil
        }
        return try? await importer.originalFiles(in: originalsFolderURL)
    }

    func downloadPreview(
        _ original: URL,
        onReady: @MainActor (URL) -> Void,
        onFailure: @MainActor (String, String) -> Void
    ) async {
        let requestToken = previewFence.next()
        do {
            try await CloudFolder.download(original, timeout: .seconds(300))
            guard previewFence.accepts(requestToken) else {
                return
            }
            onReady(original)
        } catch CloudFolderError.notDownloaded(_, _) {
            guard previewFence.accepts(requestToken) else {
                return
            }
            onFailure(
                "Couldn’t download",
                CloudFolderError.notDownloaded(count: 1, name: original.lastPathComponent).localizedDescription
            )
        } catch {
            guard previewFence.accepts(requestToken) else {
                return
            }
            onFailure("Couldn’t download", error.localizedDescription)
        }
    }

    func openArticle(_ materialEntry: ArticleEntry) async throws -> ImportPackage {
        if let packageURL = await file.packageFileURL(of: materialEntry),
           CloudFolder.contains(packageURL) {
            if !CloudFolder.isLocal(packageURL) {
                do {
                    try await CloudFolder.download(packageURL, timeout: .seconds(120))
                } catch CloudFolderError.notDownloaded(_, _) {
                    throw CloudFolderError.notDownloaded(count: 1, name: materialEntry.material.title)
                }
            }
            return try await file.openCloudArticle(materialEntry)
        }

        if await file.isUnpacked(materialEntry) {
            return try await file.openCloudArticle(materialEntry)
        }

        throw CloudFolderError.notDownloaded(count: 1, name: materialEntry.material.title)
    }
}

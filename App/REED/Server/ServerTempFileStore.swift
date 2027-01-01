import Foundation

enum ServerTempFileStore {
    static func moveDownloadedVideo(from downloadedFileURL: URL, suggestedExtension: String) throws -> URL {
        let destinationVideoURL = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString)
            .appendingPathExtension(suggestedExtension.isEmpty ? "mp4" : suggestedExtension)
        try FileManager.default.moveItem(at: downloadedFileURL, to: destinationVideoURL)
        return destinationVideoURL
    }

    static func removeTempFile(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

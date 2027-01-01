import Foundation

enum ImageThumbnailFileStore {
    static func ensureParentDirectory(for destination: URL) throws {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
    }
}

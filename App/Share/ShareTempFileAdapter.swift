import Foundation

enum ShareTempFileAdapter {
    static func writeTemporaryImage(_ data: Data, fileExtension: String, drop: (URL) throws -> Void) -> Bool {
        let temporaryURL = FileManager.default.temporaryDirectory
            .appending(path: "shared-\(UUID().uuidString)")
            .appendingPathExtension(fileExtension)
        do {
            try data.write(to: temporaryURL, options: .atomic)
            defer {
                try? FileManager.default.removeItem(at: temporaryURL)
            }
            try drop(temporaryURL)
            return true
        } catch {
            return false
        }
    }
}

import Foundation

public enum CoordinatedFileIO {
    public static func write(
        at file: URL,
        options: NSFileCoordinator.WritingOptions,
        _ write: (URL) throws -> Void
    ) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(
            writingItemAt: file,
            options: options,
            error: &coordinationError
        ) { coordinatedURL in
            do {
                try write(coordinatedURL)
            } catch {
                writeError = error
            }
        }
        if let error = coordinationError ?? writeError {
            throw error
        }
    }

    public static func read(
        at file: URL,
        _ read: (URL) -> Void
    ) throws {
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(
            readingItemAt: file,
            options: [],
            error: &coordinationError,
            byAccessor: read
        )
        if let coordinationError {
            throw coordinationError
        }
    }

    public static func placeInCloud(_ item: URL, at destination: URL) throws {
        let stagingFileURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.copyItem(at: item, to: stagingFileURL)
        defer {
            try? FileManager.default.removeItem(at: stagingFileURL)
        }

        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        try write(at: destination, options: .forReplacing) { coordinatedURL in
            if FileManager.default.fileExists(atPath: coordinatedURL.path) {
                _ = try FileManager.default.replaceItemAt(coordinatedURL, withItemAt: stagingFileURL)
            } else {
                try FileManager.default.moveItem(at: stagingFileURL, to: coordinatedURL)
            }
        }
    }

    public static func remove(at file: URL) throws {
        try write(at: file, options: .forDeleting) { coordinatedURL in
            try FileManager.default.removeItem(at: coordinatedURL)
        }
    }

    public static func readData(at url: URL) throws -> Data {
        var readError: Error?
        var payload = Data()
        try read(at: url) { coordinatedURL in
            do {
                payload = try Data(contentsOf: coordinatedURL)
            } catch {
                readError = error
            }
        }
        if let readError {
            throw readError
        }
        return payload
    }

    public static func writeAtomically(_ data: Data, to destination: URL) throws {
        let parentDirectory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        let tempName = ".\(destination.lastPathComponent).\(UUID().uuidString).tmp"
        let siblingTempURL = parentDirectory.appending(path: tempName)

        try write(at: destination, options: .forReplacing) { coordinatedURL in
            do {
                try data.write(to: siblingTempURL, options: [])
                if FileManager.default.fileExists(atPath: coordinatedURL.path) {
                    _ = try FileManager.default.replaceItemAt(coordinatedURL, withItemAt: siblingTempURL)
                } else {
                    try FileManager.default.moveItem(at: siblingTempURL, to: coordinatedURL)
                }
            } catch {
                try? FileManager.default.removeItem(at: siblingTempURL)
                throw error
            }
        }
    }
}

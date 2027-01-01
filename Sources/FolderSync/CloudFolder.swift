import Foundation

public enum CloudFolder {
    @concurrent
    public static func requestDownload(_ item: URL) async throws {
        try requireLocal(item)
    }

    public static func requireLocal(_ item: URL) throws {
        let missingFiles = missing(in: item)
        start(missingFiles)
        guard missingFiles.isEmpty else {
            throw CloudFolderError.notDownloaded(
                count: missingFiles.count,
                name: missingFiles.count == 1 ? missingFiles[0].lastPathComponent : nil
            )
        }
    }

    @concurrent
    public static func download(_ item: URL, timeout: Duration = .seconds(600)) async throws {
        var missingFiles = missing(in: item)
        start(missingFiles)

        let deadline = ContinuousClock.now + timeout
        var pollDelay = Duration.milliseconds(500)
        while !missingFiles.isEmpty {
            guard ContinuousClock.now < deadline else {
                throw CloudFolderError.notDownloaded(count: missingFiles.count)
            }
            try await Task.sleep(for: pollDelay)
            let remainingFiles = missingFiles.filter { !isLocal($0) }
            pollDelay = remainingFiles.count == missingFiles.count ? min(pollDelay * 2, .seconds(5)) : .milliseconds(500)
            missingFiles = remainingFiles
        }
    }

    public static func contains(_ file: URL) -> Bool {
        FileManager.default.fileExists(atPath: file.path)
            || FileManager.default.fileExists(atPath: placeholder(of: file).path)
    }

    @concurrent
    public static func archives(in folder: URL?, subfolder: String) async throws -> [URL] {
        guard let folder else {
            return []
        }
        let subfolderURL = folder.appending(path: subfolder)
        guard contains(subfolderURL) else {
            return []
        }
        return try await files(in: subfolderURL, withExtension: "tar")
    }

    @concurrent
    public static func files(in folder: URL, withExtension pathExtension: String? = nil) async throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .map(downloadedName)
            .filter { pathExtension == nil ? !$0.lastPathComponent.hasPrefix(".") : $0.pathExtension == pathExtension }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func start(_ files: [URL]) {
        for fileURL in files {
            try? FileManager.default.startDownloadingUbiquitousItem(at: fileURL)
            try? FileManager.default.startDownloadingUbiquitousItem(at: placeholder(of: fileURL))
        }
    }

    private static func missing(in item: URL) -> [URL] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: item.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return isLocal(item) ? [] : [item]
        }

        let resourceKeys: [URLResourceKey] = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let enumerator = FileManager.default.enumerator(at: item, includingPropertiesForKeys: resourceKeys) else {
            return []
        }
        return enumerator.compactMap { $0 as? URL }.compactMap { enumeratedURL in
            let resolvedURL = downloadedName(enumeratedURL)
            if resolvedURL != enumeratedURL {
                return resolvedURL
            }
            return isLocal(enumeratedURL) ? nil : enumeratedURL
        }
    }

    public static func isPlaceholder(_ url: URL) -> Bool {
        let fileName = url.lastPathComponent
        return fileName.hasPrefix(".") && fileName.hasSuffix(".icloud") && fileName.count > ".icloud".count + 1
    }

    public static func decodedName(of fileName: String) -> String {
        guard fileName.hasPrefix("."),
              fileName.hasSuffix(".icloud"),
              fileName.count > ".icloud".count + 1 else {
            return fileName
        }
        return String(fileName.dropFirst().dropLast(".icloud".count))
    }

    public static func decodedURL(of url: URL) -> URL {
        downloadedName(url)
    }

    public static func placeholderURL(for file: URL) -> URL {
        placeholder(of: file)
    }

    private static func downloadedName(_ url: URL) -> URL {
        let fileName = url.lastPathComponent
        let trimmedName = decodedName(of: fileName)
        guard trimmedName != fileName else {
            return url
        }
        return url.deletingLastPathComponent().appending(path: trimmedName)
    }

    private static func placeholder(of file: URL) -> URL {
        file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).icloud")
    }

    public static func isLocal(_ url: URL) -> Bool {
        var targetURL = url
        targetURL.removeAllCachedResourceValues()
        let resourceValues = try? targetURL.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard resourceValues?.isUbiquitousItem == true else {
            return FileManager.default.fileExists(atPath: targetURL.path)
        }
        return resourceValues?.ubiquitousItemDownloadingStatus == .current
    }
}

public enum CloudFolderError: LocalizedError {
    case notDownloaded(count: Int, name: String? = nil)

    public var errorDescription: String? {
        switch self {
        case let .notDownloaded(count, name):
            if let name {
                return "“\(name)” is still downloading from iCloud. Try again when it is on this device."
            }
            return count == 1
                ? "1 file is still downloading from iCloud. Try again when it is on this device."
                : "\(count) files are still downloading from iCloud. Try again when they are on this device."
        }
    }
}

import FolderSync
import Foundation

enum LocalCatalogFileStore {
    static func defaultURL() -> URL {
        FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "catalog.sqlite")
    }

    static func ensureParentDirectory(for databaseURL: URL) throws {
        let parent = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    }

    static func scanDiskEntries(in cloudRoot: URL) throws -> [CatalogDiskEntry] {
        var entries: [CatalogDiskEntry] = []
        let deliveriesFolder = cloudRoot.appending(path: "deliveries", directoryHint: .isDirectory)
        let itemsFolder = cloudRoot.appending(path: "items", directoryHint: .isDirectory)

        if FileManager.default.fileExists(atPath: deliveriesFolder.path) {
            let deliveryEntries = try StorageEntryScanner.scan(folder: deliveriesFolder)
                .filter { $0.url.pathExtension == "tar" }
            for entry in deliveryEntries {
                let stem = entry.url.deletingPathExtension().lastPathComponent
                let stateURL = itemsFolder.appending(path: stem).appending(path: "state.json")
                let stateMtime = modificationDate(of: stateURL)
                entries.append(
                    CatalogDiskEntry(
                        id: stem,
                        path: entry.url.path,
                        contentMtime: entry.modificationDate,
                        stateMtime: stateMtime,
                        isPlaceholder: entry.isPlaceholder,
                        fallbackTitle: stem
                    )
                )
            }
        }

        if FileManager.default.fileExists(atPath: itemsFolder.path) {
            let seenIDs = Set(entries.map(\.id))
            let folderEntries = try StorageEntryScanner.scan(folder: itemsFolder)
            for folderEntry in folderEntries where !seenIDs.contains(folderEntry.id) {
                let packageURL = folderEntry.url.appending(path: "package.json")
                let stateURL = folderEntry.url.appending(path: "state.json")
                let hasPackage = CloudFolder.contains(packageURL)
                let hasState = CloudFolder.contains(stateURL)
                guard hasPackage || hasState || folderEntry.isPlaceholder else {
                    continue
                }
                let isPlaceholder = folderEntry.isPlaceholder
                    || (hasPackage && !CloudFolder.isLocal(packageURL))
                entries.append(
                    CatalogDiskEntry(
                        id: folderEntry.id,
                        path: folderEntry.url.path,
                        contentMtime: modificationDate(of: packageURL) ?? folderEntry.modificationDate,
                        stateMtime: modificationDate(of: stateURL),
                        isPlaceholder: isPlaceholder,
                        fallbackTitle: folderEntry.id
                    )
                )
            }
        }

        return entries.sorted { left, right in
            left.id < right.id
        }
    }

    private static func modificationDate(of fileURL: URL) -> Date? {
        var targetURL = fileURL
        targetURL.removeAllCachedResourceValues()
        return try? targetURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}

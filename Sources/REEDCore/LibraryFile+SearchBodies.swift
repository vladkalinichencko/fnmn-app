import CryptoKit
import FolderSync
import Foundation

extension LibraryFile {
    public func searchManifestSignature() -> String? {
        let searchFiles: [URL]
        do {
            searchFiles = try FileManager.default.contentsOfDirectory(
                at: searchFolder,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
            )
        } catch CocoaError.fileReadNoSuchFile {
            return SHA256.hash(data: Data()).map { String(format: "%02x", $0) }.joined()
        } catch {
            return nil
        }
        var hasher = SHA256()
        let jsonFiles = searchFiles
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for searchFileURL in jsonFiles {
            let values = try? searchFileURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let modified = values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
            let fileSize = values?.fileSize ?? 0
            let line = "\(searchFileURL.lastPathComponent)|\(modified)|\(fileSize)\n"
            hasher.update(data: Data(line.utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func searchBodyURLs() -> (urls: [URL], incomplete: Bool) {
        let searchFiles: [URL]
        do {
            searchFiles = try FileManager.default.contentsOfDirectory(at: searchFolder, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return ([], false)
        } catch {
            return ([], true)
        }
        let sorted = searchFiles
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return (sorted, false)
    }

    public func loadSearchBody(at url: URL) -> SearchBody? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? decoder.decode(SearchBody.self, from: data)
    }

    public func searchBodies(in library: LibraryQueries) -> (bodies: [String: SearchBody], incomplete: Bool) {
        let searchFiles: [URL]
        do {
            searchFiles = try FileManager.default.contentsOfDirectory(at: searchFolder, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return ([:], false)
        } catch {
            return ([:], true)
        }
        var incomplete = false
        var bodiesByMaterialID: [String: SearchBody] = [:]
        for searchFileURL in searchFiles where searchFileURL.pathExtension == "json" {
            guard let searchBody = try? decoder.decode(SearchBody.self, from: Data(contentsOf: searchFileURL)) else {
                incomplete = true
                continue
            }
            if library.item(searchBody.materialID) != nil {
                bodiesByMaterialID[searchBody.materialID] = searchBody
            }
        }
        return (bodiesByMaterialID, incomplete)
    }

    public func removeSearchBody(_ materialID: String) {
        try? FileManager.default.removeItem(at: searchURL(materialID))
    }

    public func hasSearchBody(_ materialID: String) -> Bool {
        FileManager.default.fileExists(atPath: searchURL(materialID).path)
    }

    public func indexSearchBody(of entry: ArticleEntry) throws {
        guard entry.material.kind.hasSearchableBody else {
            return
        }
        guard !hasSearchBody(entry.material.id) else {
            return
        }
        if let packageURL = packageFileURL(of: entry),
           FileManager.default.fileExists(atPath: packageURL.path),
           CloudFolder.isLocal(packageURL) {
            let package = try decoder.decode(ImportPackage.self, from: CoordinatedFileIO.readData(at: packageURL))
            try writeSearchBody(package)
            return
        }
        let cachedTextFile = cachedFolder(of: entry).appending(path: Self.textName)
        if FileManager.default.fileExists(atPath: cachedTextFile.path) {
            let package = try decoder.decode(ImportPackage.self, from: Data(contentsOf: cachedTextFile))
            try writeSearchBody(package)
            return
        }
        guard let deliveryArchiveURL = deliveryURL(of: entry) else {
            throw LibraryError.cloudFolderMissing
        }
        let package = try DeliveryArchive(url: deliveryArchiveURL).unpack { (_: ImportPackage, _: String) in
            nil
        }
        try writeSearchBody(package)
    }

    func writeSearchBody(_ package: ImportPackage) throws {
        guard package.material.kind.hasSearchableBody else {
            return
        }
        try FileManager.default.createDirectory(at: searchFolder, withIntermediateDirectories: true)
        try encoder.encode(SearchBody(package)).write(to: searchURL(package.material.id), options: .atomic)
    }

    func searchURL(_ materialID: String) -> URL {
        searchFolder.appending(
            path: SHA256.hash(data: Data(materialID.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
        )
    }
}

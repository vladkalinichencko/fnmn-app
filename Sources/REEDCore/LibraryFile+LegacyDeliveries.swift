import CryptoKit
import FolderSync
import Foundation
import MediaPipeline

extension LibraryFile {
    public func changedDeliveries(
        _ files: [URL],
        in snapshot: LibrarySnapshot
    ) async throws -> (deliveries: [URL], snapshot: LibrarySnapshot) {
        let deliveredAtByArchive = Dictionary(
            snapshot.articles.compactMap { entry in entry.delivery.map { ($0, entry.deliveredAt) } },
            uniquingKeysWith: { first, _ in first }
        )
        let deliveredAtByMaterial = Dictionary(
            snapshot.articles.compactMap { entry in
                entry.deliveredAt.map { (entry.material.id, $0) }
            },
            uniquingKeysWith: max
        )
        let deletedAtByArchive = Dictionary(
            snapshot.deletedAt.map { (Self.deliveryName($0.key), $0.value) },
            uniquingKeysWith: max
        )

        let changedArchives = files.filter { archiveURL in
            let changedAt = Self.changeDate(of: archiveURL)
            switch deliveredAtByArchive[archiveURL.lastPathComponent] {
            case let recordedAt??:
                return changedAt.map { $0 > recordedAt } ?? false
            case .some(nil):
                return false
            case nil:
                guard let deletedAtDate = deletedAtByArchive[archiveURL.lastPathComponent] else {
                    return Self.isNewDelivery(
                        archiveURL,
                        changedAt: changedAt,
                        deliveredAt: deliveredAtByMaterial,
                        deletedAt: snapshot.deletedAt
                    )
                }
                return changedAt.map { $0 > deletedAtDate } ?? false
            }
        }
        return (changedArchives, snapshot)
    }

    private static func isNewDelivery(
        _ file: URL,
        changedAt: Date?,
        deliveredAt: [String: Date],
        deletedAt: [String: Date]
    ) -> Bool {
        guard let materialHead = materialHead(in: file) else {
            return true
        }
        if let deletedAtDate = deletedAt[materialHead.id] {
            return changedAt.map { $0 > deletedAtDate } ?? false
        }
        if materialHead.id.hasPrefix("link:"),
           let sourcePageKey = materialHead.page,
           let deletedAtDate = deletedAt["page:\(sourcePageKey)"] {
            return changedAt.map { $0 > deletedAtDate } ?? false
        }
        guard let changedAt, let recordedDeliveredAt = deliveredAt[materialHead.id] else {
            return true
        }
        return changedAt > recordedDeliveredAt
    }

    private struct MaterialHead: Decodable {
        let id: String
        let sourceURL: String?
    }

    private static func materialHead(in archive: URL) -> (id: String, page: String?)? {
        guard let archiveHandle = try? FileHandle(forReadingFrom: archive),
              let tarHeader = read(archiveHandle, count: 512),
              tarHeader.count == 512 else {
            return nil
        }
        defer {
            try? archiveHandle.close()
        }

        var octalSizeDigits = ""
        for scalar in String(decoding: tarHeader[124..<136], as: UTF8.self).unicodeScalars {
            guard scalar.value >= 48, scalar.value <= 55 else {
                break
            }
            octalSizeDigits.unicodeScalars.append(scalar)
        }

        guard let packageByteCount = Int(octalSizeDigits, radix: 8),
              packageByteCount > 0,
              let packageData = read(archiveHandle, count: min(packageByteCount, 4 * 1024 * 1024)),
              let materialJSONSlice = materialSlice(packageData),
              let decodedHead = try? JSONDecoder().decode(MaterialHead.self, from: materialJSONSlice) else {
            return nil
        }
        return (decodedHead.id, decodedHead.sourceURL.map(SourceIndex.key))
    }

    private static func materialSlice(_ data: Data) -> Data? {
        let materialKey = Data("\"material\"".utf8)
        var searchRange = data.startIndex..<data.endIndex

        while let keyRange = data.range(of: materialKey, in: searchRange) {
            var byteIndex = keyRange.upperBound

            func skipWhitespace() {
                while byteIndex < data.endIndex,
                      data[byteIndex] == 0x20
                        || data[byteIndex] == 0x09
                        || data[byteIndex] == 0x0A
                        || data[byteIndex] == 0x0D {
                    byteIndex = data.index(after: byteIndex)
                }
            }

            skipWhitespace()
            guard byteIndex < data.endIndex, data[byteIndex] == 0x3A else {
                searchRange = keyRange.upperBound..<data.endIndex
                continue
            }

            byteIndex = data.index(after: byteIndex)
            skipWhitespace()
            guard byteIndex < data.endIndex, data[byteIndex] == 0x7B else {
                searchRange = keyRange.upperBound..<data.endIndex
                continue
            }

            let objectStartIndex = byteIndex
            var braceDepth = 0
            var inString = false
            var escaped = false

            while byteIndex < data.endIndex {
                let byte = data[byteIndex]
                if inString {
                    if escaped {
                        escaped = false
                    } else if byte == 0x5C {
                        escaped = true
                    } else if byte == 0x22 {
                        inString = false
                    }
                } else if byte == 0x22 {
                    inString = true
                } else if byte == 0x7B {
                    braceDepth += 1
                } else if byte == 0x7D {
                    braceDepth -= 1
                    if braceDepth == 0 {
                        return data[objectStartIndex...byteIndex]
                    }
                }
                byteIndex = data.index(after: byteIndex)
            }
            return nil
        }
        return nil
    }

    private static func read(_ handle: FileHandle, count: Int) -> Data? {
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            guard let chunkData = try? handle.read(upToCount: count - buffer.count), !chunkData.isEmpty else {
                break
            }
            buffer.append(chunkData)
        }
        return buffer.isEmpty ? nil : buffer
    }

    public func moveIntoCloud(_ snapshot: LibrarySnapshot) throws -> LibrarySnapshot {
        let cloudRoot = try requireCloudFolder()
        var updatedSnapshot = snapshot

        for entry in snapshot.articles where entry.delivery == nil {
            let materialID = entry.material.id
            let articleFolderURL = Self.articleFolder(
                root: root,
                materialID: materialID,
                revision: snapshot.articleRevisions[materialID]
            )
            let package = try decoder.decode(
                ImportPackage.self,
                from: Data(contentsOf: articleFolderURL.appending(path: Self.textName))
            )
            let attachmentFiles = try FileManager.default.subpathsOfDirectory(atPath: articleFolderURL.path)
                .filter { $0 != Self.textName && !$0.hasPrefix(".") }
                .map { (path: $0, source: articleFolderURL.appending(path: $0)) }
                .filter { (try? $0.source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }

            let temporaryArchiveURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".tar")
            defer {
                try? FileManager.default.removeItem(at: temporaryArchiveURL)
            }

            try DeliveryArchive.write(package, files: attachmentFiles, to: temporaryArchiveURL)
            let deliveryDestinationURL = cloudRoot
                .appending(path: "deliveries")
                .appending(path: Self.deliveryName(materialID))
            try CoordinatedFileIO.placeInCloud(temporaryArchiveURL, at: deliveryDestinationURL)
            updatedSnapshot = try addCloudDelivery(deliveryDestinationURL, into: updatedSnapshot)
        }

        let appBooksDirectory = root.appending(path: "books")
        if FileManager.default.fileExists(atPath: appBooksDirectory.path) {
            try FileManager.default.removeItem(at: appBooksDirectory)
        }

        let appVideosDirectory = root.appending(path: "videos")
        for (itemID, filename) in legacyVideoFiles {
            let legacyVideoURL = appVideosDirectory.appending(path: filename)
            guard let matchingEntry = updatedSnapshot.articles.first(where: { $0.material.id == itemID }),
                  FileManager.default.fileExists(atPath: legacyVideoURL.path) else {
                continue
            }
            try storeOriginal(legacyVideoURL, of: matchingEntry)
        }
        legacyVideoFiles = [:]
        if FileManager.default.fileExists(atPath: appVideosDirectory.path) {
            try FileManager.default.removeItem(at: appVideosDirectory)
        }

        try save(updatedSnapshot, previous: snapshot)

        let appArticlesDirectory = root.appending(path: "articles")
        if FileManager.default.fileExists(atPath: appArticlesDirectory.path) {
            try FileManager.default.removeItem(at: appArticlesDirectory)
        }
        return updatedSnapshot
    }

    public func holdsMaterialsInApp(_ snapshot: LibrarySnapshot) -> Bool {
        snapshot.articles.contains { $0.delivery == nil }
            || FileManager.default.fileExists(atPath: root.appending(path: "books").path)
            || FileManager.default.fileExists(atPath: root.appending(path: "videos").path)
    }

    static func deliveryName(_ materialID: String) -> String {
        SHA256.hash(data: Data(materialID.utf8)).map { String(format: "%02x", $0) }.joined() + ".tar"
    }
}

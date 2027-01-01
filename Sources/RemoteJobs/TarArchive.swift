import Foundation

public struct TarArchive: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func unpack<Manifest: Decodable>(
        manifestName: String = "package.json",
        decoder: JSONDecoder = JSONDecoder(),
        filesInto destination: (Manifest, String) throws -> URL?
    ) throws -> Manifest {
        let archiveHandle = try FileHandle(forReadingFrom: url)
        defer {
            try? archiveHandle.close()
        }

        guard let manifestEntry = try Self.nextEntry(in: archiveHandle),
              manifestEntry.name == manifestName,
              manifestEntry.isFile else {
            throw TarArchiveError.missingPackage
        }

        let manifest = try decoder.decode(
            Manifest.self,
            from: try Self.read(manifestEntry.size, from: archiveHandle)
        )
        try Self.skipPadding(after: manifestEntry.size, in: archiveHandle)

        while let entry = try Self.nextEntry(in: archiveHandle) {
            if entry.isFile, let destinationURL = try destination(manifest, entry.name) {
                try Self.copy(entry.size, from: archiveHandle, to: destinationURL)
            } else {
                try Self.skip(entry.size, in: archiveHandle)
            }
            try Self.skipPadding(after: entry.size, in: archiveHandle)
        }
        return manifest
    }

    public static func write<Manifest: Encodable>(
        manifest: Manifest,
        manifestName: String = "package.json",
        files: [(path: String, source: URL)],
        to url: URL
    ) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let archiveHandle = try FileHandle(forWritingTo: url)
        defer {
            try? archiveHandle.close()
        }

        let manifestData = try JSONEncoder().encode(manifest)
        try archiveHandle.write(contentsOf: try header(name: manifestName, size: manifestData.count))
        try archiveHandle.write(contentsOf: manifestData)
        try archiveHandle.write(contentsOf: Data(count: (block - manifestData.count % block) % block))

        for (relativePath, sourceURL) in files {
            let fileSize = try sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try archiveHandle.write(contentsOf: try header(name: relativePath, size: fileSize))

            let sourceHandle = try FileHandle(forReadingFrom: sourceURL)
            defer {
                try? sourceHandle.close()
            }

            while let chunkData = try sourceHandle.read(upToCount: chunk), !chunkData.isEmpty {
                try archiveHandle.write(contentsOf: chunkData)
            }
            try archiveHandle.write(contentsOf: Data(count: (block - fileSize % block) % block))
        }
        try archiveHandle.write(contentsOf: Data(count: 2 * block))
    }

    private static func header(name: String, size: Int) throws -> Data {
        let (entryPrefix, entryName) = try split(name)
        var headerBytes = [UInt8](repeating: 0, count: block)

        func writeASCII(_ value: String, at offset: Int) {
            for (index, byte) in value.utf8.enumerated() {
                headerBytes[offset + index] = byte
            }
        }

        writeASCII(entryName, at: 0)
        writeASCII("0000644", at: 100)
        writeASCII("0000000", at: 108)
        writeASCII("0000000", at: 116)
        writeASCII(String(size, radix: 8).leftPadded(to: 11), at: 124)
        writeASCII("00000000000", at: 136)
        writeASCII("        ", at: 148)
        writeASCII("0", at: 156)
        writeASCII("ustar", at: 257)
        writeASCII("00", at: 263)
        writeASCII(entryPrefix, at: 345)

        let checksum = String(headerBytes.reduce(0) { $0 + Int($1) }, radix: 8).leftPadded(to: 6)
        writeASCII(checksum, at: 148)
        headerBytes[154] = 0
        return Data(headerBytes)
    }

    private static func split(_ path: String) throws -> (prefix: String, name: String) {
        if path.utf8.count <= 100 {
            return ("", path)
        }
        for slashIndex in path.indices where path[slashIndex] == "/" {
            let prefix = String(path[..<slashIndex])
            let name = String(path[path.index(after: slashIndex)...])
            if prefix.utf8.count <= 155, name.utf8.count <= 100 {
                return (prefix, name)
            }
        }
        throw TarArchiveError.pathTooLong(path)
    }

    private struct Entry {
        let name: String
        let size: Int
        let isFile: Bool
    }

    private static let block = 512
    private static let chunk = 64 * 1024

    private static func nextEntry(in archive: FileHandle) throws -> Entry? {
        let headerData = try read(block, from: archive)
        guard headerData.contains(where: { $0 != 0 }) else {
            return nil
        }

        let headerBytes = [UInt8](headerData)
        let entryName = text(headerBytes[0..<100])
        let entryPrefix = text(headerBytes[345..<500])
        guard let entrySize = Int(text(headerBytes[124..<136]).trimmingCharacters(in: .whitespaces), radix: 8) else {
            throw TarArchiveError.damaged
        }

        switch headerBytes[156] {
        case UInt8(ascii: "0"), 0:
            let fullPath = entryPrefix.isEmpty ? entryName : "\(entryPrefix)/\(entryName)"
            return Entry(name: fullPath, size: entrySize, isFile: true)
        case UInt8(ascii: "5"):
            return Entry(name: entryName, size: entrySize, isFile: false)
        case let entryType:
            throw TarArchiveError.unsupportedEntry(String(UnicodeScalar(entryType)))
        }
    }

    private static func text(_ field: ArraySlice<UInt8>) -> String {
        String(decoding: field.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func read(_ count: Int, from archive: FileHandle) throws -> Data {
        let readData = try archive.read(upToCount: count) ?? Data()
        guard readData.count == count else {
            throw TarArchiveError.damaged
        }
        return readData
    }

    private static func copy(_ count: Int, from archive: FileHandle, to destination: URL) throws {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
        }
        let destinationHandle = try FileHandle(forWritingTo: destination)
        defer {
            try? destinationHandle.close()
        }

        var remainingBytes = count
        while remainingBytes > 0 {
            let chunkData = try read(min(remainingBytes, chunk), from: archive)
            try destinationHandle.write(contentsOf: chunkData)
            remainingBytes -= chunkData.count
        }
    }

    private static func skip(_ count: Int, in archive: FileHandle) throws {
        try archive.seek(toOffset: try archive.offset() + UInt64(count))
    }

    private static func skipPadding(after size: Int, in archive: FileHandle) throws {
        let paddingBytes = (block - size % block) % block
        if paddingBytes > 0 {
            _ = try read(paddingBytes, from: archive)
        }
    }
}

public enum TarArchiveError: Error, Equatable {
    case missingPackage
    case damaged
    case unsupportedEntry(String)
    case pathTooLong(String)
}

private extension String {
    func leftPadded(to width: Int) -> String {
        String(repeating: "0", count: max(width - count, 0)) + self
    }
}

extension TarArchiveError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .missingPackage:
            "The delivery does not start with its package."
        case .damaged:
            "The delivery file is cut short or damaged."
        case let .unsupportedEntry(kind):
            "The delivery holds an entry of an unsupported kind (\(kind))."
        case let .pathTooLong(path):
            "The file path \(path) is too long for a delivery."
        }
    }
}

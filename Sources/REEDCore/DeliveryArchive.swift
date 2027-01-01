import Foundation
@_exported import RemoteJobs

public typealias DeliveryArchiveError = TarArchiveError

public struct DeliveryArchive: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func unpack<Package: Decodable>(
        decoder: JSONDecoder = JSONDecoder(),
        filesInto destination: (Package, String) throws -> URL?
    ) throws -> Package {
        try TarArchive(url: url).unpack(
            manifestName: "package.json",
            decoder: decoder,
            filesInto: destination
        )
    }

    public static func write(_ package: ImportPackage, files: [(path: String, source: URL)], to url: URL) throws {
        try TarArchive.write(
            manifest: package,
            manifestName: "package.json",
            files: files,
            to: url
        )
    }
}

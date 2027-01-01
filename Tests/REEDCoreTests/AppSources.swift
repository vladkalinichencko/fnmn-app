import Foundation
import XCTest

enum AppSources {
    static func files() throws -> [URL] {
        let url = URL(fileURLWithPath: #filePath)
        let root = sequence(first: url.deletingLastPathComponent(), next: { $0.deletingLastPathComponent() })
            .first(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("App").path) })
        let app = try XCTUnwrap(root?.appending(path: "App/REED"), "The test needs the repository root: App/ beside Package.swift.")
        let surface = try XCTUnwrap(root?.appending(path: "Packages/REEDSurface/Sources"), "The test needs Packages/REEDSurface/Sources.")
        var collected: [URL] = []
        for directory in [app, surface] {
            let files = FileManager.default
                .enumerator(at: directory, includingPropertiesForKeys: nil)?
                .allObjects
                .compactMap { $0 as? URL }
                .filter { $0.pathExtension == "swift" } ?? []
            collected.append(contentsOf: files)
        }
        return collected
    }

    static func file(named name: String) throws -> URL {
        let match = try files().first { $0.lastPathComponent == name }
        return try XCTUnwrap(match, "App/REED has no \(name).")
    }
}

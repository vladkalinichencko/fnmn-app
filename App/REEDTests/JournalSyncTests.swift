import REEDCore
import XCTest
@testable import REED

@MainActor
final class JournalSyncTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let cloud: URL
        let file: LibraryFile
    }

    private func makeFixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString)")
        let cloud = root.appending(path: "REED")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        let file = LibraryFile(url: root.appending(path: "app"), cache: root.appending(path: "cache"))
        await file.useCloudFolder(cloud)
        return Fixture(root: root, cloud: cloud, file: file)
    }

    private func journal(of device: String, in cloud: URL) -> URL {
        cloud.appending(path: "state").appending(path: "\(device).jsonl")
    }

    private func device(_ id: String) {
        UserDefaults.standard.set(id, forKey: "deviceID")
    }

    private var target: AnnotationTarget {
        AnnotationTarget(materialID: "material", piece: 0, text: "First paragraph.")
    }

    func testRepeatedFlushWritesOnlyNewEventsAndNoReadOffsets() async throws {
        let fixture = try await makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            UserDefaults.standard.removeObject(forKey: "deviceID")
        }

        device("phone")
        let phone = JournalSync(file: fixture.file)
        phone.record(.library(.mark(.highlight, target)))
        try await phone.flush()
        try await phone.flush()
        let written = try Data(contentsOf: journal(of: "phone", in: fixture.cloud))
        let event = try JSONDecoder().decode(JournalEvent.self, from: written)
        XCTAssertEqual(event.change, .library(.mark(.highlight, target)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appending(path: "app/sync.json").path))
    }

    func testAChangeThatDidNotReachTheDiskWaitsForTheNextWrite() async throws {
        let fixture = try await makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            UserDefaults.standard.removeObject(forKey: "deviceID")
        }

        let state = fixture.cloud.appending(path: "state")
        try Data().write(to: state)
        device("phone")
        let phone = JournalSync(file: fixture.file)
        phone.record(.library(.mark(.highlight, target)))
        do {
            try await phone.flush()
            XCTFail("The write should have failed while the state folder is a file")
        } catch {}
        try FileManager.default.removeItem(at: state)
        try await phone.flush()
        let written = try String(contentsOf: journal(of: "phone", in: fixture.cloud), encoding: .utf8)
        XCTAssertEqual(written.split(separator: "\n").count, 1)
    }
}

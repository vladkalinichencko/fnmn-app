import FolderSync
import Foundation
import XCTest

final class FolderSyncTests: XCTestCase {
    func testCloudFolderPlaceholderDecodingAndLocalCheck() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "folder-sync-test-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let fileURL = root.appending(path: "state.json")
        let placeholder = CloudFolder.placeholderURL(for: fileURL)
        XCTAssertTrue(CloudFolder.isPlaceholder(placeholder))
        XCTAssertFalse(CloudFolder.isPlaceholder(fileURL))
        XCTAssertEqual(CloudFolder.decodedName(of: placeholder.lastPathComponent), "state.json")
        XCTAssertEqual(CloudFolder.decodedURL(of: placeholder), fileURL)

        XCTAssertFalse(CloudFolder.contains(fileURL))
        try Data("{}".utf8).write(to: fileURL)
        XCTAssertTrue(CloudFolder.contains(fileURL))
        XCTAssertTrue(CloudFolder.isLocal(fileURL))
    }

    func testPosixStatScannerInspectsLocalFiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "posix-stat-test-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let fileURL = root.appending(path: "item.json")
        try Data("hello world".utf8).write(to: fileURL)

        let status = PosixStatScanner.inspectFile(
            at: fileURL,
            placeholderName: ".item.json.icloud",
            in: root
        )
        guard case let .local(_, size) = status else {
            XCTFail("Expected local file status")
            return
        }
        XCTAssertEqual(size, 11)

        let missingStatus = PosixStatScanner.inspectFile(
            at: root.appending(path: "missing.json"),
            placeholderName: ".missing.json.icloud",
            in: root
        )
        XCTAssertEqual(missingStatus, .missing)
    }

    func testCoordinatedFileIORoundTripsDataAtomically() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "coord-io-test-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let fileURL = root.appending(path: "nested/state.json")
        let payload = Data("{\"ok\":true}".utf8)

        try CoordinatedFileIO.writeAtomically(payload, to: fileURL)
        let readBack = try CoordinatedFileIO.readData(at: fileURL)
        XCTAssertEqual(readBack, payload)
    }
}

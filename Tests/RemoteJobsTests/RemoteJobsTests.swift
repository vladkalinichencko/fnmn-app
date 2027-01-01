import Foundation
import RemoteJobs
import XCTest

final class RemoteJobsTests: XCTestCase {
    private struct SampleManifest: Codable, Equatable {
        let id: String
        let title: String
    }

    func testTarArchiveRoundTripsManifestAndPayloadFiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "remote-jobs-tar-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let payloadSource = root.appending(path: "body.txt")
        try Data("hello remote jobs".utf8).write(to: payloadSource)

        let archiveURL = root.appending(path: "delivery.tar")
        let manifest = SampleManifest(id: "job-1", title: "Archive")
        try TarArchive.write(
            manifest: manifest,
            files: [("nested/body.txt", payloadSource)],
            to: archiveURL
        )

        let extractRoot = root.appending(path: "out")
        let decoded: SampleManifest = try TarArchive(url: archiveURL).unpack { _, relativePath in
            extractRoot.appending(path: relativePath)
        }
        XCTAssertEqual(decoded, manifest)
        let extracted = try String(contentsOf: extractRoot.appending(path: "nested/body.txt"), encoding: .utf8)
        XCTAssertEqual(extracted, "hello remote jobs")
    }

    func testRemoteEndpointAcceptsHTTPSAndLoopbackOnly() throws {
        XCTAssertTrue(RemoteEndpoint.acceptsService(try XCTUnwrap(URL(string: "https://host.ts.net"))))
        XCTAssertTrue(RemoteEndpoint.acceptsService(try XCTUnwrap(URL(string: "http://127.0.0.1:8787"))))
        XCTAssertTrue(RemoteEndpoint.acceptsService(try XCTUnwrap(URL(string: "http://localhost:8787"))))
        XCTAssertFalse(RemoteEndpoint.acceptsService(try XCTUnwrap(URL(string: "http://example.com"))))
    }

    func testRemoteErrorInfoClassifiesURLErrors() {
        let offline = RemoteErrorInfo.classify(urlError: URLError(.notConnectedToInternet), serviceName: "Companion")
        XCTAssertEqual(offline.code, "network_offline")

        let unreachable = RemoteErrorInfo.classify(urlError: URLError(.cannotFindHost), serviceName: "Companion")
        XCTAssertEqual(unreachable.code, "server_unreachable")
        XCTAssertEqual(unreachable.summary, "Could not reach Companion.")
    }
}

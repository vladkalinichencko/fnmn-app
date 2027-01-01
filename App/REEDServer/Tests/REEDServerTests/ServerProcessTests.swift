import Foundation
@testable import REEDServerCore
import XCTest

final class ServerProcessTests: XCTestCase {
    @MainActor
    func testProcessDrainsBothPipesBeforeExit() async throws {
        let result = try await ServerProcessAdapter.run(
            executable: "/bin/sh",
            arguments: ["-c", "head -c 1048576 /dev/zero >&2 && head -c 1048576 /dev/zero"]
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout.utf8.count, 1_048_576)
        XCTAssertEqual(result.stderr.utf8.count, 1_048_576)
    }
}

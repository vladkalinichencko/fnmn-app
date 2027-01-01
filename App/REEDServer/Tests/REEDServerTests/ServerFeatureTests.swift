import Foundation
import struct REEDCore.UserFacingIssue
import REEDServerCore
import XCTest

final class ServerFeatureTests: XCTestCase {
    func testHealthRejectsStaleRefreshIndependently() {
        var phase = ServerPhase.idle
        let firstID = UUID()
        let secondID = UUID()

        ServerHealth.reduce(&phase, action: .refreshRequested(requestID: firstID))
        ServerHealth.reduce(&phase, action: .refreshRequested(requestID: secondID))
        let snapshot = ServerSnapshot(
            localAddress: "http://127.0.0.1:7777",
            isLocalHealthy: true,
            tailscale: .offline(reason: "not running"),
            narration: .ready(model: "default", backend: "local"),
            checkedAt: .now
        )
        ServerHealth.reduce(&phase, action: .refreshSucceeded(requestID: firstID, snapshot: snapshot))
        if case let .refreshing(activeID, _) = phase {
            XCTAssertEqual(activeID, secondID)
        } else {
            XCTFail("Expected stale refresh to be ignored")
        }
    }

    func testCredentialsEmitsExplicitNoticeSignalOnFailure() {
        var phase = CredentialPhase.masked
        let requestID = UUID()
        let issue = UserFacingIssue(code: "keychain", summary: "Denied", detail: "Denied")

        _ = ServerCredentials.reduceWithSignal(&phase, action: .revealRequested(requestID: requestID))
        let signal = ServerCredentials.reduceWithSignal(
            &phase,
            action: .revealFailed(requestID: requestID, error: issue)
        )

        XCTAssertEqual(phase, .masked)
        XCTAssertEqual(signal, ServerCredentials.NoticeSignal(error: issue, retryAction: .copyToken))
    }

    func testSubmissionOutputsAcceptedJobWithoutTouchingJobsArray() {
        var submission = ServerSubmission.State(websiteDraft: "https://example.com")
        let requestID = UUID()
        let job = ServerJob(
            id: "job-1",
            source: .website(url: "https://example.com", folders: []),
            phase: .queued,
            updatedAt: .now
        )

        let pendingOutput = ServerSubmission.reduceWithOutput(
            &submission,
            action: .submitWebsiteRequested(requestID: requestID)
        )
        XCTAssertNil(pendingOutput)

        let accepted = ServerSubmission.reduceWithOutput(
            &submission,
            action: .submitWebsiteSucceeded(requestID: requestID, job: job)
        )
        XCTAssertEqual(accepted?.id, "job-1")
        XCTAssertEqual(submission.websiteDraft, "")
        XCTAssertEqual(submission.websiteSubmitPhase, .idle)
    }
}

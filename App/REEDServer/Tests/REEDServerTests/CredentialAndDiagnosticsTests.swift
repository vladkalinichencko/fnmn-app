import Foundation
import struct REEDCore.UserFacingIssue
import REEDServerCore
import XCTest

final class CredentialAndDiagnosticsTests: XCTestCase {
    private let baseSnapshot = ServerSnapshot(
        localAddress: "http://127.0.0.1:8765",
        isLocalHealthy: true,
        tailscale: .connected(address: "https://mac.tailnet.ts.net"),
        narration: .ready(
            model: "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16",
            backend: "mlx-audio"
        ),
        disk: .available(
            freeBytes: 120_000_000_000,
            totalBytes: 500_000_000_000
        ),
        checkedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    func testTokenGeneratorProducesUniqueURLSafeTokens() {
        let first = TokenGenerator.generate()
        let second = TokenGenerator.generate()
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"
        )

        XCTAssertEqual(first.count, 43)
        XCTAssertEqual(second.count, 43)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.unicodeScalars.allSatisfy { allowed.contains($0) })
        XCTAssertTrue(second.unicodeScalars.allSatisfy { allowed.contains($0) })
    }

    func testCredentialPhaseEnforcesConfirmationAndDropsStaleRevealResponses() {
        let firstRevealID = UUID()
        let secondRevealID = UUID()
        let rotateID = UUID()

        var state = ServerState()
        XCTAssertEqual(state.credentialPhase, .masked)
        XCTAssertFalse(state.credentialPhase.isRevealed)

        state = serverReduce(state, .revealTokenRequested(requestID: firstRevealID))
        state = serverReduce(state, .revealTokenRequested(requestID: secondRevealID))
        state = serverReduce(state, .revealTokenSucceeded(requestID: firstRevealID, token: "stale-token"))
        XCTAssertEqual(state.credentialPhase, .loadingReveal(requestID: secondRevealID))

        state = serverReduce(state, .revealTokenSucceeded(requestID: secondRevealID, token: "live-token"))
        XCTAssertEqual(state.credentialPhase, .revealed("live-token"))
        XCTAssertEqual(state.credentialPhase.revealedToken, "live-token")

        let unconfirmed = serverReduce(state, .tokenRotationConfirmed(requestID: rotateID))
        XCTAssertEqual(unconfirmed.credentialPhase, .revealed("live-token"))

        let maskedUnconfirmed = serverReduce(
            ServerState(),
            .tokenRotationConfirmed(requestID: rotateID)
        )
        XCTAssertEqual(maskedUnconfirmed.credentialPhase, .masked)

        state = serverReduce(state, .tokenRotationRequested)
        XCTAssertEqual(state.credentialPhase, .confirmingRotation(previous: .revealed("live-token")))
        XCTAssertTrue(state.credentialPhase.isConfirmingRotation)

        state = serverReduce(state, .tokenRotationCancelled)
        XCTAssertEqual(state.credentialPhase, .revealed("live-token"))

        state = serverReduce(state, .tokenRotationRequested)
        state = serverReduce(state, .tokenRotationConfirmed(requestID: rotateID))
        XCTAssertEqual(state.credentialPhase, .rotating(requestID: rotateID, previous: .revealed("live-token")))

        state = serverReduce(state, .tokenHidden)
        XCTAssertEqual(state.credentialPhase, .rotating(requestID: rotateID, previous: .revealed("live-token")))

        let failure = UserFacingIssue(
            code: "keychain_write_failed",
            summary: "Could not save server token to Keychain.",
            detail: "exit 1"
        )
        state = serverReduce(state, .tokenRotationFailed(requestID: rotateID, error: failure))
        XCTAssertEqual(state.credentialPhase, .revealed("live-token"))
        XCTAssertEqual(state.noticePhase, .failed(failure, retryAction: nil))

        state = serverReduce(state, .tokenHidden)
        XCTAssertEqual(state.credentialPhase, .masked)

        state = serverReduce(state, .tokenRotationRequested)
        state = serverReduce(state, .tokenRotationConfirmed(requestID: rotateID))
        state = serverReduce(state, .tokenRotationSucceeded(requestID: rotateID))
        XCTAssertEqual(state.credentialPhase, .masked)
    }

    @MainActor
    func testCoordinatorRevealHideAndConfirmedRotationRestartRunningServer() async {
        let port = FakeServerControlPort(snapshot: baseSnapshot)
        let coordinator = ServerCoordinator(port: port, pollInterval: .seconds(60))
        defer {
            coordinator.stopAllTasks()
        }

        coordinator.refresh()
        await waitUntil {
            if case .running = coordinator.state.serverPhase {
                return true
            }
            return false
        }

        coordinator.loadPairingLink()
        await waitUntil {
            coordinator.pairingLink != nil
        }

        coordinator.toggleTokenVisibility()
        await waitUntil {
            coordinator.state.credentialPhase == .revealed("secret-reed-token")
        }

        coordinator.requestTokenRotation()
        XCTAssertTrue(coordinator.state.credentialPhase.isConfirmingRotation)
        let rotatesBeforeConfirm = await port.rotateTokenCalls
        XCTAssertEqual(rotatesBeforeConfirm, 0)

        coordinator.cancelTokenRotation()
        XCTAssertEqual(coordinator.state.credentialPhase, .revealed("secret-reed-token"))
        let rotatesAfterCancel = await port.rotateTokenCalls
        XCTAssertEqual(rotatesAfterCancel, 0)

        coordinator.requestTokenRotation()
        coordinator.confirmTokenRotation()
        await waitUntil {
            let rotates = await port.rotateTokenCalls
            let restarts = await port.restartCalls
            return rotates == 1 && restarts == 1 && coordinator.state.credentialPhase == .masked
        }
        XCTAssertNil(coordinator.pairingLink)
    }

    @MainActor
    func testCoordinatorOfflineRotationRefreshesWithoutRestartAndPopoverCloseHidesToken() async {
        let offline = ServerSnapshot(
            localAddress: "http://127.0.0.1:8765",
            isLocalHealthy: false,
            tailscale: .offline(reason: "Funnel stopped."),
            narration: .unavailable(model: "", backend: "mlx-audio", reason: "Server offline.")
        )
        let port = FakeServerControlPort(snapshot: offline)
        let coordinator = ServerCoordinator(port: port, pollInterval: .seconds(60))
        defer {
            coordinator.stopAllTasks()
        }

        coordinator.setPopoverOpen(true)
        await waitUntil {
            if case .offline = coordinator.state.serverPhase {
                return true
            }
            return false
        }

        coordinator.revealToken()
        await waitUntil {
            coordinator.state.credentialPhase.isRevealed
        }

        coordinator.setPopoverOpen(false)
        XCTAssertEqual(coordinator.state.credentialPhase, .masked)

        coordinator.requestTokenRotation()
        coordinator.confirmTokenRotation()
        await waitUntil {
            let rotates = await port.rotateTokenCalls
            return rotates == 1 && coordinator.state.credentialPhase == .masked
        }
        let restarts = await port.restartCalls
        XCTAssertEqual(restarts, 0)
    }

    @MainActor
    func testLaunchAtLoginBootstrapToggleAndFailureHandling() async {
        let port = FakeServerControlPort(snapshot: baseSnapshot)
        await port.setLaunchAtLoginStatusHandler {
            .disabled
        }
        let toggleCounter = ToggleCounter()
        await port.setLaunchAtLoginHandler { enabled in
            let call = await toggleCounter.increment()
            if call == 2 {
                throw ServerControlError(
                    summary: "Could not disable launch at login.",
                    code: "launch_at_login_failed",
                    technicalDetail: "SMAppService rejected unregister"
                )
            }
            return enabled ? .requiresApproval : .disabled
        }

        let coordinator = ServerCoordinator(port: port, pollInterval: .seconds(60))
        defer {
            coordinator.stopAllTasks()
        }

        coordinator.bootstrapOnLaunch()
        await waitUntil {
            coordinator.state.launchAtLogin == .disabled
        }

        coordinator.setLaunchAtLogin(enabled: true)
        await waitUntil {
            coordinator.state.launchAtLogin == .requiresApproval
        }
        XCTAssertTrue(coordinator.state.launchAtLogin.isEnabled)

        coordinator.setLaunchAtLogin(enabled: false)
        await waitUntil {
            if case .failed = coordinator.state.noticePhase {
                return true
            }
            return false
        }
        XCTAssertEqual(coordinator.state.launchAtLogin, .requiresApproval)
    }

    func testHealthChecksAreIndependentAcrossAllKindsAndPhases() {
        let issue = UserFacingIssue(code: "err", summary: "Server failed", detail: "detail")
        let phases: [ServerPhase] = [
            .idle,
            .refreshing(requestID: UUID(), previous: nil),
            .running(baseSnapshot),
            .offline(baseSnapshot),
            .changing(.starting, step: .runningCommand, requestID: UUID(), previous: nil),
            .changing(.stopping, step: .runningCommand, requestID: UUID(), previous: nil),
            .changing(.restarting, step: .runningCommand, requestID: UUID(), previous: nil),
            .failed(issue, retryAction: .refresh, previous: nil),
        ]

        for phase in phases {
            let checks = ServerSelectors.healthChecks(for: ServerState(serverPhase: phase))
            XCTAssertEqual(checks.map(\.kind), HealthCheckKind.allCases)
        }

        let baseChecks = Dictionary(
            uniqueKeysWithValues: ServerSelectors.healthChecks(
                for: ServerState(serverPhase: .running(baseSnapshot))
            ).map { ($0.kind, $0) }
        )

        let offlineServerSnapshot = ServerSnapshot(
            localAddress: baseSnapshot.localAddress,
            isLocalHealthy: false,
            tailscale: baseSnapshot.tailscale,
            narration: baseSnapshot.narration,
            disk: baseSnapshot.disk
        )
        let serverOnlyChecks = Dictionary(
            uniqueKeysWithValues: ServerSelectors.healthChecks(
                for: ServerState(serverPhase: .offline(offlineServerSnapshot))
            ).map { ($0.kind, $0) }
        )
        XCTAssertEqual(serverOnlyChecks[.server]?.state, .offline)
        XCTAssertEqual(serverOnlyChecks[.network]?.state, baseChecks[.network]?.state)
        XCTAssertEqual(serverOnlyChecks[.modules]?.state, .offline)

        let offlineNetworkSnapshot = ServerSnapshot(
            localAddress: baseSnapshot.localAddress,
            isLocalHealthy: true,
            tailscale: .offline(reason: "Tailscale is stopped."),
            narration: baseSnapshot.narration,
            disk: baseSnapshot.disk
        )
        let networkOnlyChecks = Dictionary(
            uniqueKeysWithValues: ServerSelectors.healthChecks(
                for: ServerState(serverPhase: .running(offlineNetworkSnapshot))
            ).map { ($0.kind, $0) }
        )
        XCTAssertEqual(networkOnlyChecks[.server]?.state, baseChecks[.server]?.state)
        XCTAssertEqual(networkOnlyChecks[.network]?.state, .offline)
        XCTAssertEqual(networkOnlyChecks[.modules]?.state, baseChecks[.modules]?.state)

        let optionalMissingSnapshot = ServerSnapshot(
            localAddress: baseSnapshot.localAddress,
            isLocalHealthy: true,
            tailscale: baseSnapshot.tailscale,
            narration: .unavailable(model: "qwen", backend: "mlx-audio", reason: "Not installed."),
            modules: [
                ServerModuleStatus(id: "articles", name: "Articles", available: true, required: true),
                ServerModuleStatus(id: "pdf", name: "PDF", available: true, required: true),
                ServerModuleStatus(id: "video", name: "Video", available: true, required: true),
                ServerModuleStatus(id: "narration", name: "Narration", available: false, required: false, reason: "Not installed."),
            ],
            disk: baseSnapshot.disk
        )
        let optionalMissingChecks = Dictionary(
            uniqueKeysWithValues: ServerSelectors.healthChecks(
                for: ServerState(serverPhase: .running(optionalMissingSnapshot))
            ).map { ($0.kind, $0) }
        )
        XCTAssertEqual(optionalMissingChecks[.modules]?.state, .ok)
        XCTAssertEqual(optionalMissingChecks[.modules]?.value, "3/4 ready")

        let requiredMissingSnapshot = ServerSnapshot(
            localAddress: baseSnapshot.localAddress,
            isLocalHealthy: true,
            tailscale: baseSnapshot.tailscale,
            narration: baseSnapshot.narration,
            modules: [
                ServerModuleStatus(id: "articles", name: "Articles", available: true, required: true),
                ServerModuleStatus(id: "pdf", name: "PDF", available: false, required: true, reason: "Install pymupdf."),
                ServerModuleStatus(id: "video", name: "Video", available: true, required: true),
                ServerModuleStatus(id: "narration", name: "Narration", available: false, required: false, reason: "Not installed."),
            ],
            disk: baseSnapshot.disk
        )
        let requiredMissingChecks = Dictionary(
            uniqueKeysWithValues: ServerSelectors.healthChecks(
                for: ServerState(serverPhase: .running(requiredMissingSnapshot))
            ).map { ($0.kind, $0) }
        )
        XCTAssertEqual(requiredMissingChecks[.modules]?.state, .attention)
        XCTAssertEqual(requiredMissingChecks[.modules]?.value, "PDF missing")
    }

    func testDiagnosticIncludesQueueAndDiskAndNeverContainsSecrets() {
        let secretToken = "s3cr3t-r33d-t0k3n-9876543210"
        let leakyError = UserFacingIssue(
            code: "unauthorized",
            summary: "Rejected Bearer \(secretToken) and https://mac.tailnet.ts.net/health?token=\(secretToken)",
            detail: "Authorization: Bearer \(secretToken)"
        )
        let jobs = [
            ServerJob(
                id: "active-1",
                source: .website(url: "https://private.example/doc?token=\(secretToken)", folders: []),
                phase: .running(stage: "ocr", done: 1, total: 3)
            ),
            ServerJob(
                id: "queued-1",
                source: .remoteFile(fileName: "Private.pdf"),
                phase: .queued
            ),
            ServerJob(
                id: "failed-1",
                source: .remoteFile(fileName: "Broken.pdf"),
                phase: .failed(leakyError, warnings: [])
            ),
            ServerJob(
                id: "done-1",
                source: .remoteFile(fileName: "Done.pdf"),
                phase: .succeeded(warnings: [])
            ),
        ]
        let state = ServerState(
            serverPhase: .failed(leakyError, retryAction: .refresh, previous: baseSnapshot),
            jobs: jobs,
            credentialPhase: .revealed(secretToken),
            launchAtLogin: .enabled
        )

        let report = ServerSelectors.diagnosticReport(
            for: state,
            redactedSecrets: ["reed://pair?server=https://mac.tailnet.ts.net&token=\(secretToken)"],
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        XCTAssertTrue(report.contains("Launch at login: On"))
        XCTAssertTrue(report.contains("- Server: Error"))
        XCTAssertTrue(report.contains("- Network: Connected"))
        XCTAssertTrue(report.contains("- Modules: All ready"))
        XCTAssertTrue(report.contains("- Narration: Ready (optional)"))
        XCTAssertTrue(report.contains("- Active: 1"))
        XCTAssertTrue(report.contains("- Queued: 1"))
        XCTAssertTrue(report.contains("- Failed: 1"))
        XCTAssertTrue(report.contains("- Completed (recent): 1"))
        XCTAssertTrue(report.contains("- Status: Available"))
        XCTAssertTrue(report.contains("Free:"))

        XCTAssertFalse(report.contains(secretToken))
        XCTAssertFalse(report.contains("private.example"))
        XCTAssertFalse(report.contains("reed://pair"))
        XCTAssertTrue(report.contains("[REDACTED]"))

        let unavailableDiskReport = CompanionDiagnosticFormatter.format(
            serverPhase: .offline(nil),
            checks: ServerSelectors.healthChecks(for: ServerState(serverPhase: .offline(nil))),
            launchAtLogin: .unavailable(reason: "Not an app bundle."),
            queue: QueueSummary(activeCount: 0, queuedCount: 0, failedCount: 0, succeededCount: 0),
            disk: .unavailable(reason: "Volume unreadable.")
        )
        XCTAssertTrue(unavailableDiskReport.contains("Status: Unavailable (Volume unreadable.)"))
        XCTAssertTrue(unavailableDiskReport.contains("Launch at login: Unavailable (Not an app bundle.)"))
    }

    @MainActor
    func testCoordinatorCopyDiagnosticScrubsStoredTokenAndPairingLink() async {
        let actualToken = "ultra-secret-keychain-token-xyz"
        let leakySnapshot = ServerSnapshot(
            localAddress: "http://127.0.0.1:8765",
            isLocalHealthy: true,
            tailscale: .offline(reason: "Failed with token=\(actualToken)"),
            narration: .unknown(
                UserFacingIssue(
                    code: "auth_error",
                    summary: "Authorization: Bearer \(actualToken)",
                    detail: "Bearer \(actualToken)"
                )
            ),
            disk: .available(freeBytes: 42_000_000_000, totalBytes: 256_000_000_000)
        )
        let port = FakeServerControlPort(snapshot: leakySnapshot)
        await port.setTokenHandler {
            actualToken
        }

        let coordinator = ServerCoordinator(port: port, pollInterval: .seconds(60))
        defer {
            coordinator.stopAllTasks()
        }

        coordinator.refresh()
        await waitUntil {
            if case .running = coordinator.state.serverPhase {
                return true
            }
            return false
        }

        coordinator.loadPairingLink()
        await waitUntil {
            coordinator.pairingLink != nil
        }

        coordinator.copyCompanionDiagnostic()
        await waitUntil {
            await !port.copiedStrings.isEmpty
        }
        XCTAssertEqual(coordinator.state.noticePhase, .none)

        let copied = await port.copiedStrings
        guard let diagnostic = copied.last else {
            XCTFail("Expected diagnostic string to be copied")
            return
        }
        XCTAssertFalse(diagnostic.contains(actualToken))
        XCTAssertFalse(diagnostic.contains("reed://pair"))
        XCTAssertTrue(diagnostic.contains("Disk:"))
        XCTAssertTrue(diagnostic.contains("Queue:"))
        XCTAssertTrue(diagnostic.contains("[REDACTED]"))
    }

    func testLiveAdapterReportsMissingKeychainEntryAsKeychainMissing() async {
        let adapter = LiveServerControlAdapter(
            config: LiveServerControlConfig(
                keychainService: "local.reed.nonexistent.\(UUID().uuidString)",
                keychainAccount: "reed"
            )
        )
        do {
            _ = try await adapter.readToken()
            XCTFail("Expected keychain_missing error for absent service")
        } catch let error as ServerControlError {
            XCTAssertEqual(error.diagnostic.code, "keychain_missing")
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    @MainActor
    private func waitUntil(
        timeoutSeconds: Double = 2.0,
        condition: @escaping () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if await condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private actor ToggleCounter {
    private var value = 0

    func increment() -> Int {
        value += 1
        return value
    }
}

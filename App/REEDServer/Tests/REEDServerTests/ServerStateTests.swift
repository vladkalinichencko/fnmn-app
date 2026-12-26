import Foundation
import struct REEDCore.UserFacingIssue
import REEDServerCore
import XCTest

final class ServerStateTests: XCTestCase {
    private let healthySnapshot = ServerSnapshot(
        localAddress: "http://127.0.0.1:8765",
        isLocalHealthy: true,
        tailscale: .connected(address: "https://mac.tailnet.ts.net"),
        narration: .ready(
            model: "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16",
            backend: "mlx-audio"
        ),
        checkedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    private let offlineSnapshot = ServerSnapshot(
        localAddress: "http://127.0.0.1:8765",
        isLocalHealthy: false,
        tailscale: .offline(reason: "Tailscale daemon socket is not active."),
        narration: .unavailable(
            model: "",
            backend: "mlx-audio",
            reason: "Start the REED server to check audio narration availability."
        ),
        checkedAt: Date(timeIntervalSince1970: 1_700_000_010)
    )

    func testRefreshTransitionsIdleToRunningOfflineAndFailed() {
        let initial = ServerState()
        let firstID = UUID()

        let refreshing = serverReduce(initial, .refreshRequested(requestID: firstID))
        XCTAssertEqual(refreshing.serverPhase, .refreshing(requestID: firstID, previous: nil))
        XCTAssertEqual(ServerSelectors.menuBarIconKind(for: refreshing), .idle)
        XCTAssertEqual(ServerSelectors.menuBarSymbolName(for: refreshing), "circle.fill")

        let running = serverReduce(
            refreshing,
            .refreshSucceeded(requestID: firstID, snapshot: healthySnapshot)
        )
        XCTAssertEqual(running.serverPhase, .running(healthySnapshot))
        XCTAssertEqual(ServerSelectors.menuBarIconKind(for: running), .idle)
        XCTAssertEqual(ServerSelectors.menuBarSymbolName(for: running), "circle.fill")
        XCTAssertEqual(ServerSelectors.preferredAddress(for: running), "https://mac.tailnet.ts.net")

        let secondID = UUID()
        let secondRefreshing = serverReduce(running, .refreshRequested(requestID: secondID))
        XCTAssertEqual(
            secondRefreshing.serverPhase,
            .refreshing(requestID: secondID, previous: healthySnapshot)
        )

        let offline = serverReduce(
            secondRefreshing,
            .refreshSucceeded(requestID: secondID, snapshot: offlineSnapshot)
        )
        XCTAssertEqual(offline.serverPhase, .offline(offlineSnapshot))
        XCTAssertEqual(ServerSelectors.menuBarIconKind(for: offline), .idle)
        XCTAssertEqual(ServerSelectors.menuBarSymbolName(for: offline), "circle.fill")
        XCTAssertTrue(ServerSelectors.canStartServer(in: offline))
        XCTAssertFalse(ServerSelectors.canStopServer(in: offline))

        let thirdID = UUID()
        let thirdRefreshing = serverReduce(offline, .refreshRequested(requestID: thirdID))
        let failure = UserFacingIssue(
            code: "unauthorized",
            summary: "Server rejected the Keychain token.",
            detail: "GET http://127.0.0.1:8765/health returned HTTP 401"
        )
        let failed = serverReduce(
            thirdRefreshing,
            .refreshFailed(requestID: thirdID, error: failure)
        )
        XCTAssertEqual(
            failed.serverPhase,
            .failed(failure, retryAction: .refresh, previous: offlineSnapshot)
        )
        XCTAssertEqual(ServerSelectors.menuBarIconKind(for: failed), .attention)
        XCTAssertEqual(ServerSelectors.menuBarSymbolName(for: failed), "exclamationmark.circle.fill")
    }

    func testOverlappingRefreshDropsStaleResponse() {
        let firstID = UUID()
        let secondID = UUID()

        var state = ServerState()
        state = serverReduce(state, .refreshRequested(requestID: firstID))
        state = serverReduce(state, .refreshRequested(requestID: secondID))

        let afterStaleSuccess = serverReduce(
            state,
            .refreshSucceeded(requestID: firstID, snapshot: offlineSnapshot)
        )
        XCTAssertEqual(
            afterStaleSuccess.serverPhase,
            .refreshing(requestID: secondID, previous: nil)
        )

        let staleError = UserFacingIssue(
            code: "timed_out",
            summary: "Stale timeout",
            detail: "first request timed out"
        )
        let afterStaleFailure = serverReduce(
            afterStaleSuccess,
            .refreshFailed(requestID: firstID, error: staleError)
        )
        XCTAssertEqual(
            afterStaleFailure.serverPhase,
            .refreshing(requestID: secondID, previous: nil)
        )

        let finalState = serverReduce(
            afterStaleFailure,
            .refreshSucceeded(requestID: secondID, snapshot: healthySnapshot)
        )
        XCTAssertEqual(finalState.serverPhase, .running(healthySnapshot))
    }

    func testLifecycleStartStopRestartWaitingStatesAndTargetedRetry() {
        let startID = UUID()
        let startRefreshID = UUID()
        var state = ServerState(serverPhase: .offline(offlineSnapshot))

        state = serverReduce(state, .lifecycleRequested(.starting, requestID: startID))
        XCTAssertEqual(
            state.serverPhase,
            .changing(.starting, step: .runningCommand, requestID: startID, previous: offlineSnapshot)
        )
        XCTAssertFalse(ServerSelectors.canStartServer(in: state))
        XCTAssertFalse(ServerSelectors.canStopServer(in: state))
        XCTAssertFalse(ServerSelectors.canRestartServer(in: state))

        let startError = UserFacingIssue(
            code: "start_failed",
            summary: "Could not start the REED server.",
            detail: "exit code 1"
        )
        state = serverReduce(state, .lifecycleFailed(requestID: startID, error: startError))
        XCTAssertEqual(
            state.serverPhase,
            .failed(startError, retryAction: .startServer, previous: offlineSnapshot)
        )

        let retryStartID = UUID()
        state = serverReduce(state, .lifecycleRequested(.starting, requestID: retryStartID))
        state = serverReduce(
            state,
            .lifecycleSucceeded(requestID: retryStartID, nextRefreshID: startRefreshID)
        )
        XCTAssertEqual(
            state.serverPhase,
            .refreshing(requestID: startRefreshID, previous: offlineSnapshot)
        )
        state = serverReduce(
            state,
            .refreshSucceeded(requestID: startRefreshID, snapshot: healthySnapshot)
        )
        XCTAssertEqual(state.serverPhase, .running(healthySnapshot))

        let restartID = UUID()
        state = serverReduce(state, .lifecycleRequested(.restarting, requestID: restartID))
        XCTAssertEqual(
            state.serverPhase,
            .changing(.restarting, step: .runningCommand, requestID: restartID, previous: healthySnapshot)
        )
        let restartError = UserFacingIssue(
            code: "restart_failed",
            summary: "Could not restart the REED server.",
            detail: "launchctl failed"
        )
        state = serverReduce(state, .lifecycleFailed(requestID: restartID, error: restartError))
        XCTAssertEqual(
            state.serverPhase,
            .failed(restartError, retryAction: .restartServer, previous: healthySnapshot)
        )

        let stopID = UUID()
        let stopRefreshID = UUID()
        state = serverReduce(state, .lifecycleRequested(.stopping, requestID: stopID))
        XCTAssertEqual(
            state.serverPhase,
            .changing(.stopping, step: .runningCommand, requestID: stopID, previous: healthySnapshot)
        )
        state = serverReduce(state, .lifecycleSucceeded(requestID: stopID, nextRefreshID: stopRefreshID))
        state = serverReduce(state, .refreshSucceeded(requestID: stopRefreshID, snapshot: offlineSnapshot))
        XCTAssertEqual(state.serverPhase, .offline(offlineSnapshot))
    }

    func testWebsiteURLValidationRejectsEmptyAndInvalidURLs() {
        let invalidInputs = [
            "",
            "   \n  ",
            "example.com/article",
            "ftp://example.com/file.pdf",
            "javascript:alert(1)",
            "https://",
            "https://example.com/has spaces",
        ]
        for input in invalidInputs {
            let result = WebsiteURLValidator.validate(input)
            if case .success = result {
                XCTFail("Expected invalid URL for input: \(input)")
            }
        }

        let validHTTP = WebsiteURLValidator.validate("  http://example.com/post?id=1  ")
        switch validHTTP {
        case let .success(url):
            XCTAssertEqual(url.absoluteString, "http://example.com/post?id=1")
        case let .failure(error):
            XCTFail("Expected valid HTTP URL, got \(error)")
        }

        let validHTTPS = WebsiteURLValidator.validate("https://arxiv.org/abs/2501.00001")
        switch validHTTPS {
        case let .success(url):
            XCTAssertEqual(url.absoluteString, "https://arxiv.org/abs/2501.00001")
        case let .failure(error):
            XCTFail("Expected valid HTTPS URL, got \(error)")
        }
    }

    @MainActor
    func testCoordinatorLifecycleErrorAndTargetedRetry() async {
        let port = FakeServerControlPort(snapshot: healthySnapshot)
        let gate = AsyncGate()
        let attemptCounter = LockedCounter()

        await port.setStartHandler {
            let count = await attemptCounter.increment()
            if count == 1 {
                await gate.wait()
                throw ServerControlError(
                    summary: "Could not start the REED server.",
                    code: "start_failed",
                    technicalDetail: "launchctl bootstrap failed"
                )
            }
        }

        let coordinator = ServerCoordinator(port: port, pollInterval: .seconds(60))
        coordinator.startServer()

        guard case .changing(.starting, _, _, _) = coordinator.state.serverPhase else {
            XCTFail("Expected changing(.starting) immediately after startServer()")
            return
        }

        await gate.open()
        await waitUntil {
            if case .failed(_, .startServer, _) = coordinator.state.serverPhase {
                return true
            }
            return false
        }

        if case let .failed(error, retryAction, _) = coordinator.state.serverPhase {
            XCTAssertEqual(error.summary, "Could not start the REED server.")
            XCTAssertEqual(retryAction, .startServer)
            coordinator.retryServerAction(retryAction)
        } else {
            XCTFail("Expected failed state with .startServer retry")
        }

        await waitUntil {
            if case .running = coordinator.state.serverPhase {
                return true
            }
            return false
        }

        let totalStarts = await port.startCalls
        XCTAssertEqual(totalStarts, 2)
        coordinator.stopAllTasks()
    }

    @MainActor
    func testCoordinatorSubmitWebsiteImportFilePollingAndTargetedJobRetry() async {
        let port = FakeServerControlPort(snapshot: healthySnapshot)
        let websiteURL = "https://example.com/deep-dive"
        let sampleFileURL = URL(fileURLWithPath: "/tmp/research-paper.pdf")
        let submitCounter = LockedCounter()
        let pollCounter = LockedCounter()

        await port.setSubmitWebsiteHandler { url, folders in
            let attempt = await submitCounter.increment()
            return ServerJob(
                id: "web-job-\(attempt)",
                source: .website(url: url.absoluteString, folders: folders),
                phase: .queued,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(attempt))
            )
        }

        await port.setImportFileHandler { fileURL in
            ServerJob(
                id: "file-job-1",
                source: .localFile(fileURL: fileURL),
                phase: .running(stage: "ocr", done: 4, total: 20),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_050)
            )
        }

        await port.setDiskJobsHandler {
            let error = UserFacingIssue(
                code: "rate_limited",
                summary: "Site temporarily rate-limited requests",
                detail: "HTTP 429 from https://example.com/deep-dive"
            )
            let warning = UserFacingIssue(
                code: "ocr_fallback",
                summary: "Two scanned pages had low contrast.",
                detail: "Pages 7 and 12 fell back to text layer.",
                severity: .warning
            )
            let retry = await pollCounter.increment() > 1
            return [
                ServerJob(
                    id: retry ? "web-job-2" : "web-job-1",
                    source: .website(url: websiteURL, folders: ["AI"]),
                    phase: retry ? .succeeded(warnings: []) : .failed(error, warnings: [])
                ),
                ServerJob(
                    id: "file-job-1",
                    source: .remoteFile(fileName: "research-paper.pdf"),
                    phase: .succeeded(warnings: [warning])
                )
            ]
        }

        let coordinator = ServerCoordinator(port: port, pollInterval: .seconds(60))

        coordinator.updateWebsiteDraft("not-a-valid-url")
        coordinator.submitWebsite()
        if case let .failed(validationError, _, _) = coordinator.state.websiteSubmitPhase {
            XCTAssertEqual(validationError.code, "invalid_url_scheme")
        } else {
            XCTFail("Expected URL validation failure")
        }
        let submissionsBeforeValid = await port.submittedWebsites.count
        XCTAssertEqual(submissionsBeforeValid, 0)

        coordinator.updateWebsiteDraft(websiteURL)
        XCTAssertEqual(coordinator.state.websiteSubmitPhase, .idle)
        coordinator.updateCollectionDraft("AI")
        coordinator.submitWebsite()

        await waitUntil {
            coordinator.state.jobs.contains(where: { $0.id == "web-job-1" })
        }
        XCTAssertEqual(coordinator.state.websiteDraft, "")
        XCTAssertEqual(coordinator.state.websiteSubmitPhase, .idle)

        coordinator.importFile(at: sampleFileURL)
        await waitUntil {
            coordinator.state.jobs.contains(where: { $0.id == "file-job-1" })
        }
        XCTAssertEqual(coordinator.state.fileImportPhase, .idle)

        await coordinator.pollActiveJobsOnce()

        guard let failedWebJob = coordinator.state.jobs.first(where: { $0.id == "web-job-1" }) else {
            XCTFail("Expected web-job-1 in jobs")
            return
        }
        guard case let .failed(jobError, _) = failedWebJob.phase else {
            XCTFail("Expected web-job-1 to fail after poll")
            return
        }
        XCTAssertEqual(jobError.summary, "Site temporarily rate-limited requests")
        XCTAssertTrue(jobError.developerReport.contains("Code: rate_limited"))
        XCTAssertTrue(jobError.developerReport.contains("HTTP 429"))

        coordinator.copyDiagnostic(jobError.developerReport)
        await waitUntil {
            await port.copiedStrings.contains(jobError.developerReport)
        }
        XCTAssertEqual(coordinator.state.noticePhase, .none)
        let copied = await port.copiedStrings
        XCTAssertEqual(copied.last, jobError.developerReport)

        guard let finishedFileJob = coordinator.state.jobs.first(where: { $0.id == "file-job-1" }) else {
            XCTFail("Expected file-job-1 in jobs")
            return
        }
        XCTAssertEqual(finishedFileJob.source, .localFile(fileURL: sampleFileURL))
        guard case let .succeeded(warnings) = finishedFileJob.phase else {
            XCTFail("Expected file-job-1 to succeed with warnings")
            return
        }
        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(warnings[0].summary, "Two scanned pages had low contrast.")

        coordinator.retryJob(id: "web-job-1")
        await waitUntil {
            coordinator.state.jobs.contains(where: { $0.id == "web-job-2" })
        }
        XCTAssertFalse(coordinator.state.jobs.contains(where: { $0.id == "web-job-1" }))

        await coordinator.pollActiveJobsOnce()
        guard let retriedJob = coordinator.state.jobs.first(where: { $0.id == "web-job-2" }) else {
            XCTFail("Expected web-job-2 in jobs")
            return
        }
        XCTAssertEqual(retriedJob.phase, .succeeded(warnings: []))
        coordinator.stopAllTasks()
    }

    @MainActor
    func testCoordinatorCopyAddressCopyTokenAndUtilityErrorRetry() async {
        let port = FakeServerControlPort(snapshot: healthySnapshot)
        let folderCounter = LockedCounter()
        await port.setOpenCloudFolderHandler {
            let attempt = await folderCounter.increment()
            if attempt == 1 {
                throw ServerControlError(
                    summary: "REED iCloud folder does not exist yet.",
                    code: "folder_missing",
                    technicalDetail: "Missing ~/Library/Mobile Documents/com~apple~CloudDocs/REED"
                )
            }
        }

        let coordinator = ServerCoordinator(port: port, pollInterval: .seconds(60))
        coordinator.refresh()
        await waitUntil {
            if case .running = coordinator.state.serverPhase {
                return true
            }
            return false
        }

        coordinator.copyServerAddress()
        await waitUntil {
            await port.copiedStrings.contains("https://mac.tailnet.ts.net")
        }
        XCTAssertEqual(coordinator.state.noticePhase, .none)

        coordinator.copyToken()
        await waitUntil {
            await port.copiedStrings.contains("secret-reed-token")
        }
        XCTAssertEqual(coordinator.state.noticePhase, .none)

        let copied = await port.copiedStrings
        XCTAssertEqual(copied, ["https://mac.tailnet.ts.net", "secret-reed-token"])

        coordinator.openCloudFolder()
        await waitUntil {
            if case .failed(_, .openCloudFolder) = coordinator.state.noticePhase {
                return true
            }
            return false
        }
        coordinator.retryUtilityAction(.openCloudFolder)
        await waitUntil {
            let calls = await port.openCloudFolderCalls
            return calls == 2
        }
        coordinator.stopAllTasks()
    }

    @MainActor
    func testServerPublishedJobsDecodeUniformlyAcrossClients() async throws {
        let port = FakeServerControlPort(snapshot: healthySnapshot)
        let ready = try ServerWireDecoder.decodeJob(from: Data(
            #"{"id":"mine","kind":"import","url":"example.com","companion":true,"phase":"done"}"#.utf8
        ))
        let phone = try ServerWireDecoder.decodeJob(from: Data(
            #"{"id":"phone","kind":"import","url":"example.com","phase":"done"}"#.utf8
        ))
        let narration = try ServerWireDecoder.decodeJob(from: Data(
            #"{"id":"audio","kind":"narration","url":"item","phase":"done"}"#.utf8
        ))
        let failed = try ServerWireDecoder.decodeJob(from: Data(
            #"{"id":"saved","kind":"file","url":"draft.pdf","companion":true,"phase":"done","error":"Could not extract text from PDF"}"#.utf8
        ))
        XCTAssertEqual(narration.source, .other(kind: "narration", target: "item"))
        XCTAssertEqual(ready.phase, .succeeded(warnings: []))
        XCTAssertEqual(phone.phase, .succeeded(warnings: []))
        XCTAssertNotNil(failed.phase.diagnosticError)

        await port.setDiskJobsHandler {
            [ready, phone, narration, failed]
        }

        let coordinator = ServerCoordinator(port: port)
        defer {
            coordinator.stopAllTasks()
        }
        coordinator.refresh()
        await waitUntil {
            coordinator.state.jobs.count == 4
        }
        XCTAssertTrue(ServerSelectors.activeJobs(in: coordinator.state).isEmpty)
        XCTAssertEqual(coordinator.state.jobs.first { $0.id == ready.id }?.phase, .succeeded(warnings: []))
        XCTAssertEqual(coordinator.state.jobs.first { $0.id == phone.id }?.phase, .succeeded(warnings: []))
    }

    @MainActor
    func testStartServerWaitsForHealthBeforeLeavingStartingPhase() async {
        let offline = offlineSnapshot
        let healthy = healthySnapshot
        let port = FakeServerControlPort(snapshot: offline)
        let checks = LockedCounter()
        await port.setSnapshotHandler {
            let attempt = await checks.increment()
            return attempt < 3 ? offline : healthy
        }

        let coordinator = ServerCoordinator(
            port: port,
            pollInterval: .seconds(60),
            lifecyclePollInterval: .milliseconds(10),
            lifecyclePollAttempts: 6
        )
        defer {
            coordinator.stopAllTasks()
        }

        coordinator.startServer()
        await waitUntil {
            if case .running = coordinator.state.serverPhase {
                return true
            }
            return false
        }
        let startCount = await port.startCalls
        let checkCount = await checks.current()
        XCTAssertEqual(startCount, 1)
        XCTAssertGreaterThanOrEqual(checkCount, 3)
    }

    func testRefreshKeepsLifecycleButtonsEnabledAndHealthModulesDecode() throws {
        let refreshingOffline = ServerState(serverPhase: .refreshing(requestID: UUID(), previous: offlineSnapshot))
        let offlineStart = ServerSelectors.headerActions(for: refreshingOffline).first { $0.kind == .start }
        XCTAssertEqual(offlineStart?.isDisabled, false)

        let refreshingOnline = ServerState(serverPhase: .refreshing(requestID: UUID(), previous: healthySnapshot))
        let onlineStop = ServerSelectors.headerActions(for: refreshingOnline).first { $0.kind == .stop }
        XCTAssertEqual(onlineStop?.isDisabled, false)

        let healthPayload = Data(
            """
            {
              "status": "ok",
              "modules": [
                {"id": "articles", "name": "Articles", "available": true, "required": true, "reason": null},
                {"id": "pdf", "name": "PDF", "available": false, "required": true, "reason": "Install pymupdf."}
              ]
            }
            """.utf8
        )
        let modules = ServerWireDecoder.decodeHealthModules(from: healthPayload)
        XCTAssertEqual(modules.count, 2)
        XCTAssertEqual(modules[1].id, "pdf")
        XCTAssertFalse(modules[1].available)
        XCTAssertTrue(modules[1].required)
    }

    @MainActor
    func testPollingRemovesJobsMissingFromEachCompleteSnapshot() async throws {
        let port = FakeServerControlPort(snapshot: healthySnapshot)
        let coordinator = ServerCoordinator(port: port)
        defer {
            coordinator.stopAllTasks()
        }
        let failed = try ServerWireDecoder.decodeJob(from: Data(
            #"{"id":"failed","kind":"file","url":"a.pdf","phase":"failed","error":"Unreadable"}"#.utf8
        ))
        let ready = try ServerWireDecoder.decodeJob(from: Data(
            #"{"id":"ready","kind":"import","url":"example.com","phase":"done"}"#.utf8
        ))
        for snapshot in [[failed, ready], [ready], []] {
            await port.setDiskJobsHandler {
                snapshot
            }
            await coordinator.pollActiveJobsOnce()
            XCTAssertEqual(Set(coordinator.state.jobs.map(\.id)), Set(snapshot.map(\.id)))
            await port.setDiskJobsHandler {
                nil
            }
            await coordinator.pollActiveJobsOnce()
            XCTAssertEqual(Set(coordinator.state.jobs.map(\.id)), Set(snapshot.map(\.id)))
        }
    }

    func testWireDecodersParseServerAndTailscalePayloads() throws {
        let runningJobJSON = Data(
            """
            {
              "id": "abc123",
              "url": "https://example.com/post",
              "phase": "running",
              "stage": "fetchingPage",
              "done": 2,
              "total": 5,
              "error": null,
              "error_code": null,
              "error_detail": null,
              "warnings": []
            }
            """.utf8
        )
        let runningJob = try ServerWireDecoder.decodeJob(from: runningJobJSON)
        XCTAssertEqual(runningJob.id, "abc123")
        XCTAssertEqual(runningJob.phase, .running(stage: "fetchingPage", done: 2, total: 5))

        let fallbackErrorJobJSON = Data(
            """
            {
              "id": "def456",
              "url": "https://paywalled.example/article",
              "phase": "done",
              "stage": null,
              "done": null,
              "total": null,
              "error": "Page requires login or subscription",
              "error_code": "access_denied",
              "error_detail": "HTTP 403 for https://paywalled.example/article",
              "warnings": [
                {
                  "code": "captions_unavailable",
                  "summary": "Captions were unavailable.",
                  "detail": "No subtitle track found"
                }
              ]
            }
            """.utf8
        )
        let fallbackJob = try ServerWireDecoder.decodeJob(from: fallbackErrorJobJSON)
        guard case let .failed(error, warnings) = fallbackJob.phase else {
            XCTFail("Expected done job with error to decode as .failed")
            return
        }
        XCTAssertEqual(error.summary, "Page requires login or subscription")
        XCTAssertEqual(error.code, "access_denied")
        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(warnings[0].summary, "Captions were unavailable.")

        let narrationReadyJSON = Data(
            """
            {
              "available": true,
              "model": "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16",
              "backend": "mlx-audio",
              "reason": null
            }
            """.utf8
        )
        let narrationReady = try ServerWireDecoder.decodeNarrationStatus(from: narrationReadyJSON)
        XCTAssertEqual(
            narrationReady,
            .ready(model: "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16", backend: "mlx-audio")
        )

        let narrationUnavailableJSON = Data(
            """
            {
              "available": false,
              "model": "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16",
              "backend": "mlx-audio",
              "reason": "mlx-audio is not installed on Mac."
            }
            """.utf8
        )
        let narrationUnavailable = try ServerWireDecoder.decodeNarrationStatus(from: narrationUnavailableJSON)
        XCTAssertEqual(
            narrationUnavailable,
            .unavailable(
                model: "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16",
                backend: "mlx-audio",
                reason: "mlx-audio is not installed on Mac."
            )
        )

        let tailscaleJSON = Data(
            """
            {
              "BackendState": "Running",
              "Self": {
                "DNSName": "vlad-mac.tail1234.ts.net.",
                "Online": true
              }
            }
            """.utf8
        )
        let tailscaleStatus = try ServerWireDecoder.decodeTailscaleStatus(from: tailscaleJSON)
        XCTAssertEqual(tailscaleStatus, .connected(address: "https://vlad-mac.tail1234.ts.net"))
    }

    @MainActor
    func testCoordinatorOverlappingRefreshDropsLateResponse() async {
        let port = FakeServerControlPort(snapshot: healthySnapshot)
        let firstEntered = AsyncGate()
        let firstRelease = AsyncGate()
        let callCounter = LockedCounter()
        let offline = offlineSnapshot
        let healthy = healthySnapshot

        await port.setSnapshotHandler {
            let index = await callCounter.increment()
            if index == 1 {
                await firstEntered.open()
                await firstRelease.wait()
                return offline
            }
            return healthy
        }

        let coordinator = ServerCoordinator(port: port, pollInterval: .seconds(60))
        coordinator.refresh()
        await firstEntered.wait()

        coordinator.refresh()
        await waitUntil {
            coordinator.state.serverPhase == .running(healthy)
        }

        await firstRelease.open()
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(coordinator.state.serverPhase, .running(healthy))
        coordinator.stopAllTasks()
    }

    @MainActor
    func testCoordinatorFileImportFailureAndTargetedRetry() async {
        let port = FakeServerControlPort(snapshot: healthySnapshot)
        let fileURL = URL(fileURLWithPath: "/tmp/book.epub")
        let counter = LockedCounter()

        await port.setImportFileHandler { url in
            let attempt = await counter.increment()
            if attempt == 1 {
                throw ServerControlError(
                    summary: "REED server is offline. Start the server first.",
                    code: "server_offline",
                    technicalDetail: "POST /files failed with connection refused"
                )
            }
            return ServerJob(
                id: "epub-job-1",
                source: .localFile(fileURL: url),
                phase: .queued
            )
        }

        let coordinator = ServerCoordinator(port: port, pollInterval: .seconds(60))
        coordinator.importFile(at: fileURL)

        await waitUntil {
            if case .failed(_, fileURL) = coordinator.state.fileImportPhase {
                return true
            }
            return false
        }

        if case let .failed(error, failedURL) = coordinator.state.fileImportPhase {
            XCTAssertEqual(error.code, "server_offline")
            XCTAssertEqual(failedURL, fileURL)
        } else {
            XCTFail("Expected file import failure state")
        }

        coordinator.retryFileImport()
        await waitUntil {
            coordinator.state.fileImportPhase == .idle
                && coordinator.state.jobs.contains(where: { $0.id == "epub-job-1" })
        }

        let totalImports = await port.importedFiles.count
        XCTAssertEqual(totalImports, 2)
        coordinator.stopAllTasks()
    }

    func testStatusTitleHasNoMiddleDotAndJobsSummaryCountsActiveAndQueued() {
        let error = UserFacingIssue(
            code: "test_error",
            summary: "Failed",
            detail: "detail"
        )
        let phases: [ServerPhase] = [
            .idle,
            .refreshing(requestID: UUID(), previous: nil),
            .running(healthySnapshot),
            .offline(offlineSnapshot),
            .changing(.starting, step: .runningCommand, requestID: UUID(), previous: nil),
            .changing(.stopping, step: .runningCommand, requestID: UUID(), previous: nil),
            .changing(.restarting, step: .runningCommand, requestID: UUID(), previous: nil),
            .failed(error, retryAction: .refresh, previous: nil),
        ]
        let runningJob = ServerJob(
            id: "run-1",
            source: .remoteFile(fileName: "Book.pdf"),
            phase: .running(stage: "ocr", done: 10, total: 20)
        )
        let queuedJob = ServerJob(
            id: "queue-1",
            source: .remoteFile(fileName: "Next.pdf"),
            phase: .queued
        )
        for phase in phases {
            let state = ServerState(serverPhase: phase, jobs: [runningJob, queuedJob])
            let title = ServerSelectors.statusTitle(for: state)
            XCTAssertFalse(title.contains("·"), "Unexpected middle dot in status title: \(title)")
        }

        let mixedState = ServerState(serverPhase: .running(healthySnapshot), jobs: [runningJob, queuedJob])
        XCTAssertEqual(ServerSelectors.jobsSummary(in: mixedState), "1 active, 1 queued")

        let queuedOnlyState = ServerState(serverPhase: .running(healthySnapshot), jobs: [queuedJob])
        XCTAssertEqual(ServerSelectors.jobsSummary(in: queuedOnlyState), "1 queued")

        let idleState = ServerState(serverPhase: .running(healthySnapshot), jobs: [])
        XCTAssertNil(ServerSelectors.jobsSummary(in: idleState))
    }

    @MainActor
    func testLateListCannotUndoANewerEmptyList() async {
        let port = FakeServerControlPort(snapshot: healthySnapshot)
        let coordinator = ServerCoordinator(port: port)
        defer {
            coordinator.stopAllTasks()
        }
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (response, release) = AsyncStream<[ServerJob]>.makeStream()
        await port.setDiskJobsHandler {
            signal.yield(())
            return await response.first { _ in true }
        }
        let older = Task {
            await coordinator.pollActiveJobsOnce()
        }
        for await _ in started {
            break
        }
        await port.setDiskJobsHandler {
            []
        }
        await coordinator.pollActiveJobsOnce()
        let old = ServerJob(
            id: "old",
            source: .remoteFile(fileName: "Old.pdf"),
            phase: .succeeded(warnings: [])
        )
        release.yield([old])
        release.finish()
        await older.value
        XCTAssertTrue(coordinator.state.jobs.isEmpty)
    }

    func testHistoryLimitNeverHidesActiveJobsOrUnresolvedFailures() throws {
        let issue = UserFacingIssue(code: "unreadable", summary: "Unreadable", detail: "Bad file")
        let failure = ServerJob(
            id: "failed",
            source: .localFile(fileURL: URL(fileURLWithPath: "/tmp/book.pdf")),
            phase: .failed(issue, warnings: [])
        )
        let active = (0..<32).map { index in
            ServerJob(
                id: "active-\(index)",
                source: .remoteFile(fileName: "Book.pdf"),
                phase: index.isMultiple(of: 2) ? .queued : .running(stage: "ocr", done: 1, total: 3)
            )
        }
        let history = (0..<40).map { index in
            ServerJob(
                id: "done-\(index)",
                source: .remoteFile(fileName: "Book.pdf"),
                phase: .succeeded(warnings: [])
            )
        }
        let state = serverReduce(ServerState(), .diskJobsLoaded(history + active + [failure]))
        XCTAssertEqual(ServerSelectors.jobsSummary(in: state), "16 active, 16 queued")
        XCTAssertEqual(Set(ServerSelectors.pollingJobIDs(in: state)), Set(active.map(\.id)))
        XCTAssertEqual(Set(ServerSelectors.visibleJobs(in: state).map(\.id)), Set((active + [failure]).map(\.id)))
        XCTAssertEqual(state.jobs.count, active.count + 1 + 20)
        let retry = serverReduce(state, .retryJobRequested(jobID: failure.id, requestID: UUID()))
        let refreshed = serverReduce(retry, .diskJobsLoaded(history + active))
        XCTAssertEqual(ServerSelectors.jobsSummary(in: refreshed), "17 active, 16 queued")
    }

    func testSortedJobsPlacesRunningBeforeQueuedBeforeRecent() {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let queuedFirstAlpha = ServerJob(
            id: "000-queued",
            source: .remoteFile(fileName: "Queued.pdf"),
            phase: .queued,
            updatedAt: timestamp
        )
        let runningLastAlpha = ServerJob(
            id: "zzz-running",
            source: .remoteFile(fileName: "Running.pdf"),
            phase: .running(stage: "ocr", done: 150, total: 271),
            updatedAt: timestamp
        )
        let doneRecent = ServerJob(
            id: "aaa-done",
            source: .remoteFile(fileName: "Done.pdf"),
            phase: .succeeded(warnings: []),
            updatedAt: timestamp.addingTimeInterval(100)
        )

        let state = serverReduce(
            ServerState(),
            .diskJobsLoaded([doneRecent, queuedFirstAlpha, runningLastAlpha])
        )
        XCTAssertEqual(state.jobs.map(\.id), ["zzz-running", "000-queued", "aaa-done"])
        XCTAssertEqual(ServerSelectors.visibleJobs(in: state).map(\.id), ["zzz-running", "000-queued"])
    }

    @MainActor
    func testCoordinatorPollsWhilePopoverIsOpenEvenWhenJobsStartEmpty() async {
        let port = FakeServerControlPort(snapshot: healthySnapshot)
        let listCalls = LockedCounter()
        await port.setDiskJobsHandler {
            let count = await listCalls.increment()
            if count >= 2 {
                return [
                    ServerJob(
                        id: "external-job-1",
                        source: .remoteFile(fileName: "BatchBook.pdf"),
                        phase: .running(stage: "ocr", done: 12, total: 100)
                    )
                ]
            }
            return []
        }

        let coordinator = ServerCoordinator(port: port, pollInterval: .milliseconds(30))
        coordinator.setPopoverOpen(true)

        await waitUntil(timeoutSeconds: 2.0) {
            coordinator.state.jobs.contains(where: { $0.id == "external-job-1" })
        }
        XCTAssertTrue(coordinator.state.jobs.contains(where: { $0.id == "external-job-1" }))

        coordinator.setPopoverOpen(false)
        coordinator.stopAllTasks()
    }

    func testOfflineAndAttentionNeededAlwaysEmitNonEmptyStatusReason() {
        let detailedIssue = UserFacingIssue(
            code: "unauthorized",
            summary: "Server rejected the Keychain token.",
            detail: "HTTP 401"
        )
        let emptyIssue = UserFacingIssue(
            code: "unknown",
            summary: "   ",
            detail: "No summary"
        )
        let phasesNeedingReason: [ServerPhase] = [
            .offline(nil),
            .offline(offlineSnapshot),
            .failed(detailedIssue, retryAction: .refresh, previous: nil),
            .failed(detailedIssue, retryAction: .startServer, previous: offlineSnapshot),
            .failed(emptyIssue, retryAction: .restartServer, previous: healthySnapshot),
        ]
        for phase in phasesNeedingReason {
            let reason = ServerSelectors.statusReason(for: ServerState(serverPhase: phase))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            XCTAssertFalse(reason.isEmpty, "Expected non-empty reason for \(phase)")
        }

        XCTAssertEqual(
            ServerSelectors.statusReason(for: ServerState(serverPhase: .failed(detailedIssue, retryAction: .refresh, previous: nil))),
            "Server rejected the Keychain token."
        )

        let quietPhases: [ServerPhase] = [
            .idle,
            .refreshing(requestID: UUID(), previous: nil),
            .running(healthySnapshot),
        ]
        for phase in quietPhases {
            XCTAssertNil(ServerSelectors.statusReason(for: ServerState(serverPhase: phase)))
        }
        for action in ServerLifecycleAction.allCases {
            for step in ServerLifecycleStep.allCases {
                let phase = ServerPhase.changing(action, step: step, requestID: UUID(), previous: nil)
                XCTAssertEqual(
                    ServerSelectors.statusReason(for: ServerState(serverPhase: phase)),
                    action.tooltip(for: step)
                )
            }
        }
    }

    func testHeaderActionsAreDistinctAndValidAcrossAllPhases() {
        let issue = UserFacingIssue(code: "err", summary: "Failed", detail: "detail")
        var allPhases: [ServerPhase] = [
            .idle,
            .refreshing(requestID: UUID(), previous: nil),
            .refreshing(requestID: UUID(), previous: offlineSnapshot),
            .refreshing(requestID: UUID(), previous: healthySnapshot),
            .running(healthySnapshot),
            .offline(nil),
            .offline(offlineSnapshot),
            .failed(issue, retryAction: .refresh, previous: nil),
            .failed(issue, retryAction: .refresh, previous: healthySnapshot),
            .failed(issue, retryAction: .startServer, previous: offlineSnapshot),
            .failed(issue, retryAction: .stopServer, previous: healthySnapshot),
            .failed(issue, retryAction: .restartServer, previous: healthySnapshot),
        ]
        for action in ServerLifecycleAction.allCases {
            for step in ServerLifecycleStep.allCases {
                allPhases.append(.changing(action, step: step, requestID: UUID(), previous: offlineSnapshot))
            }
        }

        for phase in allPhases {
            let actions = ServerSelectors.headerActions(for: ServerState(serverPhase: phase))
            XCTAssertFalse(actions.isEmpty, "Expected header actions for \(phase)")
            XCTAssertEqual(Set(actions.map(\.kind)).count, actions.count, "Duplicate action kind in \(phase)")
            XCTAssertEqual(Set(actions.map(\.symbolName)).count, actions.count, "Duplicate symbol in \(phase)")
            XCTAssertTrue(
                actions.allSatisfy { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                "Empty title in \(phase)"
            )
            XCTAssertTrue(
                actions.allSatisfy { !$0.tooltip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                "Empty tooltip in \(phase)"
            )
            XCTAssertTrue(
                actions.contains(where: { $0.kind == .stopAndQuit }),
                "Missing quit action in \(phase)"
            )
            let symbols = Set(actions.map(\.symbolName))
            XCTAssertFalse(
                symbols.contains("arrow.clockwise") && symbols.contains("arrow.trianglehead.2.clockwise"),
                "Duplicate circular arrow symbols in \(phase): \(symbols)"
            )
        }

        for action in ServerLifecycleAction.allCases {
            let requestID = UUID()
            let initial = serverReduce(
                ServerState(serverPhase: .offline(offlineSnapshot)),
                .lifecycleRequested(action, requestID: requestID)
            )
            let stale = serverReduce(initial, .lifecycleStepChanged(.waitingForHealth, requestID: UUID()))
            XCTAssertEqual(stale.serverPhase, initial.serverPhase)

            let waiting = serverReduce(initial, .lifecycleStepChanged(.waitingForHealth, requestID: requestID))
            let startActions = ServerSelectors.headerActions(for: initial)
            let waitingActions = ServerSelectors.headerActions(for: waiting)
            let busyStart = startActions.filter(\.isBusy)
            let busyWaiting = waitingActions.filter(\.isBusy)
            XCTAssertEqual(busyStart.count, 1)
            XCTAssertEqual(busyWaiting.count, 1)
            let expectedKind: ServerHeaderActionKind = switch action {
            case .starting: .start
            case .stopping: .stop
            case .restarting: .restart
            }
            XCTAssertEqual(busyStart[0].kind, expectedKind)
            XCTAssertEqual(busyWaiting[0].kind, expectedKind)
            XCTAssertNotEqual(busyStart[0].tooltip, busyWaiting[0].tooltip)
        }

        let failedStart = ServerState(serverPhase: .failed(issue, retryAction: .startServer, previous: offlineSnapshot))
        let retryStart = ServerSelectors.headerActions(for: failedStart).first { $0.kind == .start }
        XCTAssertEqual(retryStart?.tooltip.contains(issue.summary), true)

        let offlineActions = ServerSelectors.headerActions(for: ServerState(serverPhase: .offline(offlineSnapshot)))
        XCTAssertTrue(offlineActions.contains(where: { $0.kind == .start && $0.symbolName == "play.fill" && $0.isProminent }))
        XCTAssertFalse(offlineActions.contains(where: { $0.kind == .restart }))

        let runningActions = ServerSelectors.headerActions(for: ServerState(serverPhase: .running(healthySnapshot)))
        XCTAssertTrue(runningActions.contains(where: { $0.kind == .restart && $0.symbolName == "arrow.trianglehead.2.clockwise" }))
        XCTAssertTrue(runningActions.contains(where: { $0.kind == .stop && $0.symbolName == "stop.fill" }))
    }

    func testClearFailedDismissesFailedJobsWithoutTouchingActiveJobsAndHidesStaleFailures() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let issue = UserFacingIssue(
            code: "pdf_unreadable",
            summary: "Could not extract text from PDF",
            detail: "No text layer"
        )
        let running = ServerJob(
            id: "running-1",
            source: .remoteFile(fileName: "Active.pdf"),
            phase: .running(stage: "ocr", done: 1, total: 5),
            updatedAt: now
        )
        let retrying = ServerJob(
            id: "retrying-1",
            source: .localFile(fileURL: URL(fileURLWithPath: "/tmp/Retry.pdf")),
            phase: .retrying(requestID: UUID()),
            updatedAt: now
        )
        let queued = ServerJob(
            id: "queued-1",
            source: .remoteFile(fileName: "Queued.pdf"),
            phase: .queued,
            updatedAt: now
        )
        let recentFailure = ServerJob(
            id: "failed-recent",
            source: .remoteFile(fileName: "Recent.pdf"),
            phase: .failed(issue, warnings: []),
            updatedAt: now.addingTimeInterval(-3600)
        )
        let staleFailure = ServerJob(
            id: "failed-stale",
            source: .remoteFile(fileName: "Stale.pdf"),
            phase: .failed(issue, warnings: []),
            updatedAt: now.addingTimeInterval(-(ServerSelectors.failedJobMaxAge + 60))
        )
        let succeeded = ServerJob(
            id: "done-1",
            source: .remoteFile(fileName: "Done.pdf"),
            phase: .succeeded(warnings: []),
            updatedAt: now
        )

        let state = ServerState(
            serverPhase: .running(healthySnapshot),
            jobs: [running, retrying, queued, recentFailure, staleFailure, succeeded]
        )

        let visibleIDs = Set(ServerSelectors.visibleJobs(in: state, now: now).map(\.id))
        XCTAssertEqual(visibleIDs, Set(["running-1", "retrying-1", "queued-1", "failed-recent"]))

        let staleOnlyState = ServerState(serverPhase: .running(healthySnapshot), jobs: [staleFailure])
        XCTAssertEqual(ServerSelectors.menuBarIconKind(for: staleOnlyState, now: now), .idle)

        let recentOnlyState = ServerState(serverPhase: .running(healthySnapshot), jobs: [recentFailure])
        XCTAssertEqual(ServerSelectors.menuBarIconKind(for: recentOnlyState, now: now), .attention)

        let cleared = serverReduce(state, .failedJobsCleared)
        XCTAssertEqual(cleared.jobs.map(\.id), ["running-1", "retrying-1", "queued-1", "done-1"])
        XCTAssertTrue(ServerSelectors.failedJobs(in: cleared).isEmpty)
    }

    @MainActor
    func testCoordinatorClearFailedJobsCancelsOnlyFailedJobsAndSurfacesErrors() async {
        let port = FakeServerControlPort(snapshot: healthySnapshot)
        let issue = UserFacingIssue(
            code: "pdf_unreadable",
            summary: "Could not extract text from PDF",
            detail: "No text layer"
        )
        let running = ServerJob(
            id: "running-1",
            source: .remoteFile(fileName: "Active.pdf"),
            phase: .running(stage: "ocr", done: 2, total: 10)
        )
        let failedOne = ServerJob(
            id: "failed-1",
            source: .remoteFile(fileName: "Bad1.pdf"),
            phase: .failed(issue, warnings: [])
        )
        let failedTwo = ServerJob(
            id: "failed-2",
            source: .remoteFile(fileName: "Bad2.pdf"),
            phase: .failed(issue, warnings: [])
        )

        let coordinator = ServerCoordinator(port: port, pollInterval: .seconds(60))
        defer {
            coordinator.stopAllTasks()
        }

        let removed = LockedCounter()
        await port.setDiskJobsHandler {
            let count = await removed.increment()
            return count == 1 ? [running, failedOne, failedTwo] : [running]
        }

        coordinator.refresh()
        await waitUntil {
            coordinator.state.jobs.count == 3
        }

        coordinator.clearFailedJobs()
        await waitUntil {
            let cancelled = await port.cancelledJobIDs
            return cancelled.count == 2
        }

        let cancelled = await port.cancelledJobIDs
        XCTAssertEqual(Set(cancelled), Set(["failed-1", "failed-2"]))
        XCTAssertEqual(coordinator.state.jobs.map(\.id), ["running-1"])

        await port.setDiskJobsHandler {
            [running, failedOne]
        }
        await coordinator.pollActiveJobsOnce()
        await port.setCancelJobHandler { _ in
            throw ServerControlError(
                summary: "REED server is offline. Start the server first.",
                code: "server_offline",
                technicalDetail: "DELETE /jobs/failed-1 failed"
            )
        }
        coordinator.clearFailedJobs()
        await waitUntil {
            if case .failed = coordinator.state.noticePhase {
                return true
            }
            return false
        }
        guard case let .failed(noticeError, _) = coordinator.state.noticePhase else {
            XCTFail("Expected notice error when clearing failed jobs fails")
            return
        }
        XCTAssertEqual(noticeError.code, "server_offline")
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

private actor LockedCounter {
    private var value = 0

    func increment() -> Int {
        value += 1
        return value
    }

    func current() -> Int {
        value
    }
}

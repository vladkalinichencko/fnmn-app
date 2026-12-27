import REEDCore
import XCTest
@testable import REED

@MainActor
private final class FakeNarrationAudioEngine: NarrationAudioEngine {
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 30
    var isPlaying = false
    var onFinish: ((Bool) -> Void)?
    private(set) var lastPreparedData: Data?
    private(set) var rate: Float = 1.0
    private(set) var stopCount = 0

    func prepare(audioData: Data) throws {
        lastPreparedData = audioData
    }

    func play(at time: TimeInterval, rate: Float) {
        currentTime = time
        self.rate = rate
        isPlaying = true
    }

    func pause() {
        isPlaying = false
    }

    func seek(to time: TimeInterval) {
        currentTime = time
    }

    func setRate(_ rate: Float) {
        self.rate = rate
    }

    func stop() {
        isPlaying = false
        stopCount += 1
    }
}

@MainActor
private final class FakeNarrationServerPort: ServerPort {
    var startHandler: ((String) async throws -> String)?
    var jobReplies: [ServerJob] = []
    var audioData = Data("RIFF-fake-wav".utf8)
    var timeline: NarrationTimeline?
    private(set) var startCalls = 0
    private(set) var forgottenJobs: [String] = []

    func startNarration(
        itemID: String,
        title: String,
        blocks: [NarrationBlock],
        voice: String?,
        connection: ServerConnection
    ) async throws -> String {
        startCalls += 1
        if let startHandler {
            return try await startHandler(itemID)
        }
        return "narration-job-1"
    }

    func job(_ id: String, connection: ServerConnection) async throws -> ServerJob {
        if !jobReplies.isEmpty {
            return jobReplies.removeFirst()
        }
        return ServerJob(id: id, phase: .done, stage: "narration", done: 2, total: 2, error: nil)
    }

    func narrationAudio(jobID: String, connection: ServerConnection) async throws -> Data {
        audioData
    }

    func narrationTimeline(jobID: String, connection: ServerConnection) async throws -> NarrationTimeline {
        if let timeline {
            return timeline
        }
        return NarrationTimeline(
            itemID: "article:test",
            model: "kokoro",
            duration: 30,
            format: "wav",
            segments: [
                NarrationSegment(piece: 1, start: 0, end: 10, text: "First"),
                NarrationSegment(piece: 2, start: 10, end: 20, text: "Second"),
                NarrationSegment(piece: 3, start: 20, end: 30, text: "Third"),
            ]
        )
    }

    func narrationStatus(connection: ServerConnection) async throws -> NarrationStatus {
        NarrationStatus(available: true, model: "kokoro", backend: "mlx-audio", reason: nil)
    }

    func check(connection: ServerConnection) async throws {
    }

    func startJob(url: URL, connection: ServerConnection) async throws -> ServerJob {
        fatalError("unused")
    }

    func startFileJob(
        file: URL,
        connection: ServerConnection,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) async throws -> ServerJob {
        fatalError("unused")
    }

    func delivery(
        of id: String,
        connection: ServerConnection,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) async throws -> URL {
        fatalError("unused")
    }

    func startVideoDownload(url: URL, connection: ServerConnection) async throws -> ServerJob {
        fatalError("unused")
    }

    func videoFile(
        of id: String,
        connection: ServerConnection,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) async throws -> URL {
        fatalError("unused")
    }

    func forget(_ id: String, connection: ServerConnection) async throws {
        forgottenJobs.append(id)
    }

    func retryCaptions(for url: URL, connection: ServerConnection) async throws -> ServerJob {
        fatalError("unused")
    }
}

private final class StaticConnectionStorage: ServerConnectionStorage {
    var stored: ServerConnection?

    init(_ stored: ServerConnection?) {
        self.stored = stored
    }

    func load() -> ServerConnection? {
        stored
    }

    func save(_ connection: ServerConnection) throws {
        stored = connection
    }
}

final class AudioNarrationTests: XCTestCase {
    func testNarrationReducerWalksLifecycleAndDropsStaleRequests() {
        var state = NarrationState()
        state = narrationReduce(state, .start(requestID: 1))
        XCTAssertEqual(state.phase, .preparing(stage: "Starting narration", done: nil, total: nil, jobID: nil))

        state = narrationReduce(state, .progress(requestID: 1, stage: "Generating narration 1 of 2", done: 50, total: 100, jobID: "job-1"))
        XCTAssertEqual(state.phase, .preparing(stage: "Generating narration 1 of 2", done: 50, total: 100, jobID: "job-1"))

        let staleProgress = narrationReduce(state, .progress(requestID: 99, stage: "Stale", done: 0, total: 100, jobID: "old"))
        XCTAssertEqual(staleProgress, state)

        state = narrationReduce(state, .downloading(requestID: 1))
        XCTAssertEqual(state.phase, .downloading)

        state = narrationReduce(state, .ready(requestID: 1, piece: 2, currentTime: 10, duration: 30))
        XCTAssertEqual(state.phase, .playing(piece: 2, currentTime: 10, duration: 30, rate: 1.0))

        state = narrationReduce(state, .setRate(1.5))
        XCTAssertEqual(state.phase, .playing(piece: 2, currentTime: 10, duration: 30, rate: 1.5))

        state = narrationReduce(state, .pause)
        XCTAssertEqual(state.phase, .paused(piece: 2, currentTime: 10, duration: 30, rate: 1.5))

        let ignoredTick = narrationReduce(state, .tick(piece: 3, currentTime: 22, duration: 30))
        XCTAssertEqual(ignoredTick, state)

        state = narrationReduce(state, .resume)
        XCTAssertEqual(state.phase, .playing(piece: 2, currentTime: 10, duration: 30, rate: 1.5))

        state = narrationReduce(state, .finished(duration: 30))
        XCTAssertEqual(state.phase, .paused(piece: 2, currentTime: 30, duration: 30, rate: 1.5))

        let staleFailure = narrationReduce(
            state,
            .failed(
                requestID: 0,
                UserFacingIssue.from(code: "timeout", message: "Timed out", retryAction: .narration)
            )
        )
        XCTAssertEqual(staleFailure, state)

        state = narrationReduce(state, .stop)
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(state.requestID, 2)
    }

    func testTimelineLookupFindsActiveNextAndPreviousSegments() {
        let timeline = NarrationTimeline(
            itemID: "article:test",
            model: "kokoro",
            duration: 30,
            format: "wav",
            segments: [
                NarrationSegment(piece: 1, start: 0, end: 10, text: "One"),
                NarrationSegment(piece: 2, start: 10, end: 20, text: "Two"),
                NarrationSegment(piece: 4, start: 20, end: 30, text: "Three"),
            ]
        )

        XCTAssertEqual(timeline.segment(at: 0)?.piece, 1)
        XCTAssertEqual(timeline.segment(at: 14.5)?.piece, 2)
        XCTAssertEqual(timeline.segment(at: 30)?.piece, 4)
        XCTAssertEqual(timeline.segment(forPiece: 4)?.start, 20)
        XCTAssertEqual(timeline.nextSegment(after: 12)?.piece, 4)
        XCTAssertNil(timeline.nextSegment(after: 25))
        XCTAssertEqual(timeline.previousSegment(before: 10.5)?.piece, 1)
        XCTAssertEqual(timeline.previousSegment(before: 15.0)?.piece, 2)
    }

    func testTimelineDecodesLegacyPayloadWithoutWordsAndFallsBackProportionally() throws {
        let legacyJSON = """
        {
          "item_id": "article:legacy",
          "model": "kokoro",
          "duration": 4.0,
          "format": "wav",
          "segments": [
            { "piece": 1, "start": 0.0, "end": 4.0, "text": "Hello brave world." }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(NarrationTimeline.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.alignment)
        XCTAssertEqual(decoded.segments[0].words, [])

        let cursor = try XCTUnwrap(decoded.cursor(at: 1.9))
        XCTAssertEqual(cursor.piece, 1)
        XCTAssertEqual(cursor.alignment, .proportional)
        XCTAssertEqual(cursor.word?.text, "brave")

        let highlight = try XCTUnwrap(
            NarrationAligner.highlight(
                for: cursor,
                in: decoded.segments[0],
                renderedText: "Hello brave world."
            )
        )
        XCTAssertEqual(highlight.activeSpan, TextSpan(start: 6, length: 5))
        XCTAssertEqual(highlight.spokenEnd, 11)
    }

    func testAlignmentPrefersModelWordsAndFallsBackWhenSpokenTextDiverges() throws {
        let segment = NarrationSegment(
            piece: 5,
            start: 10.0,
            end: 13.0,
            text: "Formula.",
            alignment: .model,
            words: [NarrationWord(text: "Formula.", start: 10.0, end: 13.0, charStart: 0, charEnd: 8)]
        )
        let timeline = NarrationTimeline(
            itemID: "article:math",
            model: "aligned",
            duration: 13.0,
            format: "wav",
            alignment: .model,
            segments: [segment]
        )

        let cursor = try XCTUnwrap(timeline.cursor(at: 11.5))
        XCTAssertEqual(cursor.alignment, .model)
        XCTAssertEqual(cursor.word?.text, "Formula.")

        let highlight = try XCTUnwrap(
            NarrationAligner.highlight(
                for: cursor,
                in: segment,
                renderedText: "E = mc^2"
            )
        )
        XCTAssertGreaterThan(highlight.spokenEnd, 0)
        XCTAssertLessThanOrEqual(highlight.spokenEnd, "E = mc^2".utf16.count)
    }

    @MainActor
    func testSkipTenSecondsSeekToPieceAndCursorSync() async throws {
        let cacheRoot = FileManager.default.temporaryDirectory.appending(path: "narration-sync-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: cacheRoot)
        }
        let connection = try ServerConnection(address: "https://reed.example.ts.net", token: "secret")
        let port = FakeNarrationServerPort()
        port.timeline = NarrationTimeline(
            itemID: "article:sync",
            model: "aligned",
            duration: 40,
            format: "wav",
            alignment: .model,
            segments: [
                NarrationSegment(
                    piece: 1,
                    start: 0,
                    end: 20,
                    text: "One two three",
                    alignment: .model,
                    words: [
                        NarrationWord(text: "One", start: 0, end: 6, charStart: 0, charEnd: 3),
                        NarrationWord(text: "two", start: 6, end: 13, charStart: 4, charEnd: 7),
                        NarrationWord(text: "three", start: 13, end: 20, charStart: 8, charEnd: 13),
                    ]
                ),
                NarrationSegment(
                    piece: 2,
                    start: 20,
                    end: 40,
                    text: "Four five"
                ),
            ]
        )
        let engine = FakeNarrationAudioEngine()
        engine.duration = 40
        let player = AudioNarrationPlayer(
            server: ServerLink(port: port, storage: StaticConnectionStorage(connection)),
            cacheRoot: cacheRoot,
            engine: engine,
            pollStep: .milliseconds(5),
            tickInterval: .seconds(60)
        )

        var cursors: [NarrationCursor] = []
        player.onCursorChanged = { cursor in
            cursors.append(cursor)
        }

        player.start(
            itemID: "article:sync",
            title: "Sync",
            blocks: [NarrationBlock(index: 1, text: "One two three"), NarrationBlock(index: 2, text: "Four five")],
            startPiece: 1
        )
        await waitUntil {
            player.phase.isPlaying
        }

        XCTAssertEqual(NarrationState.skipInterval, 10)
        player.skip(by: NarrationState.skipInterval)
        XCTAssertEqual(engine.currentTime, 10)
        XCTAssertEqual(player.cursor?.word?.text, "two")

        player.skip(by: -NarrationState.skipInterval)
        XCTAssertEqual(engine.currentTime, 0)
        XCTAssertEqual(player.cursor?.word?.text, "One")

        player.togglePlayPause()
        XCTAssertFalse(player.phase.isPlaying)

        player.seek(toPiece: 2, fraction: 0.5, resumeIfPaused: true)
        XCTAssertTrue(player.phase.isPlaying)
        XCTAssertEqual(player.phase.activePiece, 2)
        XCTAssertGreaterThanOrEqual(engine.currentTime, 20)
        XCTAssertTrue(cursors.contains { $0.piece == 2 })
        player.stop()
    }

    @MainActor
    func testPlayerGeneratesCachesReusesCacheAndAdvancesPieces() async throws {
        let cacheRoot = FileManager.default.temporaryDirectory.appending(path: "narration-cache-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: cacheRoot)
        }
        let connection = try ServerConnection(address: "https://reed.example.ts.net", token: "secret")
        let port = FakeNarrationServerPort()
        let server = ServerLink(port: port, storage: StaticConnectionStorage(connection))
        let engine = FakeNarrationAudioEngine()
        let player = AudioNarrationPlayer(
            server: server,
            cacheRoot: cacheRoot,
            engine: engine,
            pollStep: .milliseconds(5),
            tickInterval: .seconds(60)
        )

        var reportedPieces: [Int] = []
        player.onActivePieceChanged = { piece in
            reportedPieces.append(piece)
        }

        let blocks = [
            NarrationBlock(index: 1, text: "First"),
            NarrationBlock(index: 2, text: "Second"),
            NarrationBlock(index: 3, text: "Third"),
        ]
        player.start(itemID: "article:test", title: "Test", blocks: blocks, startPiece: 2)
        await waitUntil {
            player.phase.isPlaying
        }

        XCTAssertEqual(port.startCalls, 1)
        XCTAssertEqual(port.forgottenJobs, ["narration-job-1"])
        XCTAssertEqual(player.phase.activePiece, 2)
        XCTAssertEqual(reportedPieces, [2])
        XCTAssertEqual(engine.currentTime, 10)

        player.nextBlock()
        XCTAssertEqual(player.phase.activePiece, 3)
        XCTAssertEqual(reportedPieces, [2, 3])

        player.setRate(1.5)
        XCTAssertEqual(engine.rate, 1.5)

        player.togglePlayPause()
        XCTAssertFalse(engine.isPlaying)
        XCTAssertFalse(player.phase.isPlaying)

        player.togglePlayPause()
        engine.duration = 60
        engine.currentTime = 35
        engine.pause()
        player.pollTickOnce()
        XCTAssertFalse(player.phase.isPlaying)
        player.togglePlayPause()
        XCTAssertEqual(engine.currentTime, 35)
        engine.pause()
        player.pollTickOnce()
        engine.onFinish?(true)
        XCTAssertEqual(player.phase.currentTime, 60)
        player.togglePlayPause()
        XCTAssertEqual(engine.currentTime, 0)
        engine.onFinish?(false)
        XCTAssertEqual(player.phase.issue?.code, "narration_playback_failed")

        player.stop()
        XCTAssertEqual(player.phase, .idle)

        let secondEngine = FakeNarrationAudioEngine()
        let cachedPlayer = AudioNarrationPlayer(
            server: server,
            cacheRoot: cacheRoot,
            engine: secondEngine,
            pollStep: .milliseconds(5),
            tickInterval: .seconds(60)
        )
        cachedPlayer.start(itemID: "article:test", title: "Test", blocks: blocks, startPiece: 1)
        await waitUntil {
            cachedPlayer.phase.isPlaying
        }

        XCTAssertEqual(port.startCalls, 1)
        XCTAssertEqual(port.forgottenJobs.count, 1)
        XCTAssertEqual(cachedPlayer.phase.activePiece, 1)
        cachedPlayer.stop()

        port.audioData = Data("changed".utf8)
        cachedPlayer.start(
            itemID: "article:test",
            title: "Test",
            blocks: [NarrationBlock(index: 1, text: "Changed")]
        )
        await waitUntil {
            cachedPlayer.phase.isPlaying
        }
        XCTAssertEqual(port.startCalls, 2)
        XCTAssertEqual(secondEngine.lastPreparedData, port.audioData)
        cachedPlayer.stop()

        cachedPlayer.start(
            itemID: "article:test",
            title: "Test",
            blocks: [NarrationBlock(index: 4, text: "Changed")]
        )
        await waitUntil {
            cachedPlayer.phase.isPlaying
        }
        XCTAssertEqual(port.startCalls, 3)
        XCTAssertEqual(port.forgottenJobs.count, 3)
        cachedPlayer.stop()
    }

    @MainActor
    func testNarrationCacheCannotEscapeItsRoot() async throws {
        let sandbox = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: sandbox)
        }
        let cacheRoot = sandbox.appending(path: "cache")
        let connection = try ServerConnection(address: "https://reed.example.ts.net", token: "secret")
        let port = FakeNarrationServerPort()
        port.timeline = NarrationTimeline(
            itemID: "..",
            model: "kokoro",
            duration: 30,
            format: "wav",
            segments: [NarrationSegment(piece: 1, start: 0, end: 30, text: "First")]
        )
        let player = AudioNarrationPlayer(
            server: ServerLink(port: port, storage: StaticConnectionStorage(connection)),
            cacheRoot: cacheRoot,
            engine: FakeNarrationAudioEngine(),
            pollStep: .milliseconds(5),
            tickInterval: .seconds(60)
        )
        player.start(itemID: "..", title: "Test", blocks: [NarrationBlock(index: 1, text: "First")])
        await waitUntil {
            player.phase.isPlaying
        }
        XCTAssertTrue(player.phase.isPlaying)
        player.stop()

        let folders = try FileManager.default.contentsOfDirectory(at: cacheRoot, includingPropertiesForKeys: nil)
        let folder = try XCTUnwrap(folders.first)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "audio.wav")), port.audioData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.appending(path: "audio.wav").path))
    }

    @MainActor
    func testPlayerReportsErrorAndRecoversOnRetry() async throws {
        let cacheRoot = FileManager.default.temporaryDirectory.appending(path: "narration-retry-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: cacheRoot)
        }
        let connection = try ServerConnection(address: "https://reed.example.ts.net", token: "secret")
        let port = FakeNarrationServerPort()
        var shouldFail = true
        port.startHandler = { _ in
            if shouldFail {
                throw ServerError.unavailable("mlx-audio is not installed on this server")
            }
            return "narration-job-retry"
        }

        let server = ServerLink(port: port, storage: StaticConnectionStorage(connection))
        let engine = FakeNarrationAudioEngine()
        let player = AudioNarrationPlayer(
            server: server,
            cacheRoot: cacheRoot,
            engine: engine,
            pollStep: .milliseconds(5),
            tickInterval: .seconds(60)
        )

        let blocks = [NarrationBlock(index: 1, text: "First")]
        player.start(itemID: "article:test", title: "Test", blocks: blocks, startPiece: 1)
        await waitUntil {
            player.phase.issue != nil
        }

        let issue = try XCTUnwrap(player.phase.issue)
        XCTAssertEqual(issue.code, "narration_unavailable")
        XCTAssertTrue(issue.developerReport.contains("mlx-audio"))

        shouldFail = false
        player.retry()
        await waitUntil {
            player.phase.isPlaying
        }

        XCTAssertEqual(player.phase.activePiece, 1)
        player.stop()
    }

    @MainActor
    func testStaleNarrationJobIsDroppedAfterStop() async throws {
        let cacheRoot = FileManager.default.temporaryDirectory.appending(path: "narration-stale-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: cacheRoot)
        }
        let connection = try ServerConnection(address: "https://reed.example.ts.net", token: "secret")
        let port = FakeNarrationServerPort()
        var pendingContinuation: CheckedContinuation<String, Error>?
        port.startHandler = { _ in
            try await withCheckedThrowingContinuation { continuation in
                pendingContinuation = continuation
            }
        }

        let server = ServerLink(port: port, storage: StaticConnectionStorage(connection))
        let engine = FakeNarrationAudioEngine()
        let player = AudioNarrationPlayer(
            server: server,
            cacheRoot: cacheRoot,
            engine: engine,
            pollStep: .milliseconds(5),
            tickInterval: .seconds(60)
        )

        player.start(
            itemID: "article:test",
            title: "Test",
            blocks: [NarrationBlock(index: 1, text: "First")],
            startPiece: 1
        )
        await waitUntil {
            pendingContinuation != nil
        }

        player.stop()
        XCTAssertEqual(player.phase, .idle)

        pendingContinuation?.resume(returning: "stale-job-id")
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(player.phase, .idle)
        XCTAssertFalse(engine.isPlaying)
    }

    @MainActor
    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0 ..< 80 {
            if condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

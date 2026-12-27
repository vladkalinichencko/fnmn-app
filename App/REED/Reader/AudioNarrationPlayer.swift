import AVFoundation
import CryptoKit
import Foundation
import Observation
import REEDCore

@MainActor
protocol NarrationAudioEngine: AnyObject {
    var onFinish: ((Bool) -> Void)? {
        get set
    }
    var currentTime: TimeInterval {
        get
    }
    var duration: TimeInterval {
        get
    }
    var isPlaying: Bool {
        get
    }
    func prepare(audioData: Data) throws
    func play(at time: TimeInterval, rate: Float)
    func pause()
    func seek(to time: TimeInterval)
    func setRate(_ rate: Float)
    func stop()
}

@MainActor
final class AVAudioPlayerEngine: NSObject, NarrationAudioEngine, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    var onFinish: ((Bool) -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if player === self.player {
            onFinish?(flag)
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }

    var currentTime: TimeInterval {
        player?.currentTime ?? 0
    }

    var duration: TimeInterval {
        player?.duration ?? 0
    }

    var isPlaying: Bool {
        player?.isPlaying ?? false
    }

    func prepare(audioData: Data) throws {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        let audioPlayer = try AVAudioPlayer(data: audioData)
        audioPlayer.delegate = self
        audioPlayer.enableRate = true
        audioPlayer.prepareToPlay()
        player = audioPlayer
    }

    func play(at time: TimeInterval, rate: Float) {
        guard let player else {
            return
        }
        player.currentTime = min(max(time, 0), player.duration)
        player.rate = rate
        if !player.play() {
            onFinish?(false)
        }
    }

    func pause() {
        player?.pause()
    }

    func seek(to time: TimeInterval) {
        guard let player else {
            return
        }
        player.currentTime = min(max(time, 0), player.duration)
    }

    func setRate(_ rate: Float) {
        player?.rate = rate
    }

    func stop() {
        player?.stop()
        player = nil
    }
}

@MainActor @Observable
final class AudioNarrationPlayer {
    private(set) var state = NarrationState()
    private(set) var timeline: NarrationTimeline?
    private(set) var cursor: NarrationCursor?
    @ObservationIgnored var onActivePieceChanged: ((Int) -> Void)?
    @ObservationIgnored var onCursorChanged: ((NarrationCursor) -> Void)?

    var phase: NarrationPhase {
        state.phase
    }

    @ObservationIgnored private let server: ServerLink
    @ObservationIgnored private let cacheRoot: URL
    @ObservationIgnored private let engine: any NarrationAudioEngine
    @ObservationIgnored private let pollStep: Duration
    @ObservationIgnored private let tickInterval: Duration
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var lastReportedPiece: Int?
    @ObservationIgnored private var lastReportedWord: (piece: Int, wordIndex: Int?)?
    @ObservationIgnored private var lastRequest: (narration: NarrationRequest, startPiece: Int?)?

    init(
        server: ServerLink,
        cacheRoot: URL = AudioNarrationPlayer.defaultCacheRoot,
        engine: (any NarrationAudioEngine)? = nil,
        pollStep: Duration = .seconds(1),
        tickInterval: Duration = .milliseconds(50)
    ) {
        self.server = server
        self.cacheRoot = cacheRoot
        self.engine = engine ?? AVAudioPlayerEngine()
        self.pollStep = pollStep
        self.tickInterval = tickInterval
        self.engine.onFinish = { [weak self] success in
            guard let self else {
                return
            }
            stopTicking()
            if success {
                apply(.finished(duration: engineDuration))
            } else {
                let issue = UserFacingIssue.from(
                    code: "narration_playback_failed",
                    message: "Could not play the narration.",
                    retryAction: .narration
                )
                apply(.failed(requestID: state.requestID, issue))
            }
        }
    }

    private var engineDuration: TimeInterval {
        max(engine.duration, timeline?.duration ?? 0)
    }

    static var defaultCacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "REED/narration")
    }

    static func narrationBlocks(
        from document: ReaderDocument,
        plainText: (String) -> String
    ) -> [NarrationBlock] {
        var blocks: [NarrationBlock] = []
        for (index, block) in document.blocks.enumerated() {
            if index == document.repeatedTitle || index == document.lead {
                continue
            }
            let renderedText: String
            switch block {
            case let .heading(_, title):
                renderedText = plainText(title)
            case let .text(markdown):
                renderedText = plainText(markdown)
            case .image, .video, .interactive:
                continue
            }
            let trimmedText = renderedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedText.isEmpty else {
                continue
            }
            blocks.append(NarrationBlock(index: index, text: trimmedText))
        }
        return blocks
    }

    func start(
        itemID: String,
        title: String,
        blocks: [NarrationBlock],
        startPiece: Int? = nil
    ) {
        start(NarrationRequest(itemID: itemID, title: title, blocks: blocks), at: startPiece)
    }

    func retry() {
        guard let lastRequest else {
            return
        }
        start(lastRequest.narration, at: lastRequest.startPiece)
    }

    private func start(_ request: NarrationRequest, at startPiece: Int?) {
        lastRequest = (request, startPiece)
        activeTask?.cancel()
        activeTask = nil
        stopTicking()
        engine.stop()
        timeline = nil
        cursor = nil
        lastReportedPiece = nil
        lastReportedWord = nil

        let requestID = state.requestID + 1
        apply(.start(requestID: requestID))

        activeTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            await self.loadAndPlay(request, requestID: requestID, startPiece: startPiece)
        }
    }

    func togglePlayPause() {
        switch state.phase {
        case .playing:
            engine.pause()
            stopTicking()
            apply(.pause)
        case let .paused(_, currentTime, duration, _):
            let resumeTime = currentTime >= duration ? 0 : currentTime
            apply(.resume)
            startTicking()
            engine.play(at: resumeTime, rate: state.rate)
        case .idle, .preparing, .downloading, .failed:
            break
        }
    }

    func skip(by delta: TimeInterval) {
        guard let currentTime = state.phase.currentTime,
              let duration = state.phase.duration else {
            return
        }
        seek(to: currentTime + delta, duration: duration)
    }

    func seek(to time: TimeInterval) {
        guard let duration = state.phase.duration else {
            return
        }
        seek(to: time, duration: duration)
    }

    func seek(toPiece piece: Int, fraction: Double = 0, resumeIfPaused: Bool = true) {
        guard let duration = state.phase.duration,
              let targetTime = timeline?.time(forPiece: piece, fraction: fraction) else {
            return
        }
        seek(to: targetTime, duration: duration)
        if resumeIfPaused, case .paused = state.phase {
            apply(.resume)
            startTicking()
            engine.play(at: min(max(targetTime, 0), max(duration, 0)), rate: state.rate)
        }
    }

    func segment(forPiece piece: Int) -> NarrationSegment? {
        timeline?.segment(forPiece: piece)
    }

    func nextBlock() {
        guard let currentTime = state.phase.currentTime,
              let duration = state.phase.duration,
              let nextSegment = timeline?.nextSegment(after: currentTime) else {
            return
        }
        seek(to: nextSegment.start, duration: duration)
    }

    func previousBlock() {
        guard let currentTime = state.phase.currentTime,
              let duration = state.phase.duration,
              let previousSegment = timeline?.previousSegment(before: currentTime) else {
            return
        }
        seek(to: previousSegment.start, duration: duration)
    }

    func setRate(_ newRate: Float) {
        apply(.setRate(newRate))
        if state.phase.isPlaying {
            engine.setRate(state.rate)
        }
    }

    func stop() {
        activeTask?.cancel()
        activeTask = nil
        stopTicking()
        engine.stop()
        timeline = nil
        cursor = nil
        lastReportedPiece = nil
        lastReportedWord = nil
        apply(.stop)
    }

    func pollTickOnce() {
        guard case .playing = state.phase else {
            return
        }
        let currentTime = engine.currentTime
        let resolvedCursor = timeline?.cursor(at: currentTime)
        let activePiece = resolvedCursor?.piece ?? state.phase.activePiece ?? 0
        cursor = resolvedCursor
        apply(.tick(piece: activePiece, currentTime: currentTime, duration: engineDuration))
        if let resolvedCursor {
            notifyCursorIfChanged(resolvedCursor)
        } else {
            notifyPieceIfChanged(activePiece)
        }
        if !engine.isPlaying {
            stopTicking()
            apply(.pause)
        }
    }

    private func loadAndPlay(
        _ request: NarrationRequest,
        requestID: Int,
        startPiece: Int?
    ) async {
        guard !request.blocks.isEmpty else {
            let issue = UserFacingIssue.from(
                code: "empty_document",
                message: "No readable text was found to narrate.",
                detail: "Narration blocks were empty for \(request.itemID).",
                retryAction: nil
            )
            apply(.failed(requestID: requestID, issue))
            return
        }

        let directory = await Self.cacheDirectory(for: request, in: cacheRoot)
        let cached = await Self.loadCachedNarration(in: directory, itemID: request.itemID)
        guard !Task.isCancelled, state.requestID == requestID else {
            return
        }
        if let cached {
            beginPlayback(
                requestID: requestID,
                audioData: cached.audioData,
                narrationTimeline: cached.timeline,
                startPiece: startPiece
            )
            return
        }

        let connection: ServerConnection
        do {
            connection = try server.configured()
        } catch {
            let issue = UserFacingIssue.from(
                code: "not_configured",
                message: error.localizedDescription,
                detail: "ServerConnectionError.notConfigured",
                retryAction: .narration
            )
            apply(.failed(requestID: requestID, issue))
            return
        }

        do {
            let jobID = try await server.port.startNarration(
                itemID: request.itemID,
                title: request.title,
                blocks: request.blocks,
                voice: request.voice,
                connection: connection
            )
            guard !Task.isCancelled, state.requestID == requestID else {
                return
            }

            apply(
                .progress(
                    requestID: requestID,
                    stage: "Waiting for Companion",
                    done: nil,
                    total: nil,
                    jobID: jobID
                )
            )

            let initialJob = ServerJob(
                id: jobID,
                phase: .queued,
                stage: "narration",
                done: nil,
                total: nil,
                error: nil
            )
            let finishedJob = try await server.port.finished(
                initialJob,
                connection: connection,
                pollStep: pollStep
            ) { [weak self] step in
                guard let self else {
                    return
                }
                let donePercent = step.fraction.map { Int(($0 * 100).rounded()) }
                let totalPercent = step.fraction == nil ? nil : 100
                self.apply(
                    .progress(
                        requestID: requestID,
                        stage: step.text,
                        done: donePercent,
                        total: totalPercent,
                        jobID: jobID
                    )
                )
            }

            guard !Task.isCancelled, state.requestID == requestID else {
                return
            }

            if finishedJob.phase == .failed {
                apply(.failed(requestID: requestID, finishedJob.failureIssue(retryAction: .narration)))
                return
            }

            apply(.downloading(requestID: requestID))
            let fetchedTimeline = try await server.port.narrationTimeline(jobID: jobID, connection: connection)
            try Task.checkCancellation()
            let audioData = try await server.port.narrationAudio(jobID: jobID, connection: connection)

            await Self.saveCachedNarration(audioData: audioData, narrationTimeline: fetchedTimeline, in: directory)
            guard !Task.isCancelled, state.requestID == requestID else {
                return
            }

            beginPlayback(
                requestID: requestID,
                audioData: audioData,
                narrationTimeline: fetchedTimeline,
                startPiece: startPiece
            )
            try? await server.port.forget(jobID, connection: connection)
        } catch is CancellationError {
            return
        } catch let serverError as ServerError {
            guard state.requestID == requestID else {
                return
            }
            apply(.failed(requestID: requestID, issue(for: serverError)))
        } catch {
            guard state.requestID == requestID else {
                return
            }
            apply(.failed(requestID: requestID, UserFacingIssue.from(error: error, retryAction: .narration)))
        }
    }

    private func beginPlayback(
        requestID: Int,
        audioData: Data,
        narrationTimeline: NarrationTimeline,
        startPiece: Int?
    ) {
        guard state.requestID == requestID else {
            return
        }
        do {
            try engine.prepare(audioData: audioData)
        } catch {
            apply(.failed(requestID: requestID, UserFacingIssue.from(error: error, retryAction: .narration)))
            return
        }

        timeline = narrationTimeline
        let duration = engineDuration
        let initialSegment = startPiece.flatMap { narrationTimeline.segment(forPiece: $0) }
            ?? narrationTimeline.segments.first
        let initialTime = min(max(initialSegment?.start ?? 0, 0), duration)
        let initialPiece = initialSegment?.piece ?? startPiece ?? 0
        let initialCursor = narrationTimeline.cursor(at: initialTime)
        cursor = initialCursor

        apply(
            .ready(
                requestID: requestID,
                piece: initialPiece,
                currentTime: initialTime,
                duration: duration
            )
        )
        if let initialCursor {
            notifyCursorIfChanged(initialCursor)
        } else {
            notifyPieceIfChanged(initialPiece)
        }
        startTicking()
        engine.play(at: initialTime, rate: state.rate)
    }

    private func seek(to targetTime: TimeInterval, duration: TimeInterval) {
        let clampedDuration = max(duration, 0)
        let clampedTime = min(max(targetTime, 0), clampedDuration)
        engine.seek(to: clampedTime)
        let resolvedCursor = timeline?.cursor(at: clampedTime)
        let targetPiece = resolvedCursor?.piece ?? state.phase.activePiece ?? 0
        cursor = resolvedCursor
        apply(.seek(piece: targetPiece, time: clampedTime, duration: clampedDuration))
        if let resolvedCursor {
            notifyCursorIfChanged(resolvedCursor)
        } else {
            notifyPieceIfChanged(targetPiece)
        }
    }

    private func startTicking() {
        stopTicking()
        let interval = tickInterval
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else {
                    return
                }
                self.pollTickOnce()
                if !self.state.phase.isPlaying {
                    return
                }
            }
        }
    }

    private func stopTicking() {
        tickTask?.cancel()
        tickTask = nil
    }

    private func notifyCursorIfChanged(_ nextCursor: NarrationCursor) {
        notifyPieceIfChanged(nextCursor.piece)
        let key = (piece: nextCursor.piece, wordIndex: nextCursor.wordIndex)
        if let lastReportedWord,
           lastReportedWord.piece == key.piece,
           lastReportedWord.wordIndex == key.wordIndex {
            return
        }
        lastReportedWord = key
        onCursorChanged?(nextCursor)
    }

    private func notifyPieceIfChanged(_ piece: Int) {
        guard piece != lastReportedPiece else {
            return
        }
        lastReportedPiece = piece
        onActivePieceChanged?(piece)
    }

    private func apply(_ action: NarrationAction) {
        state = narrationReduce(state, action)
    }

    private func issue(for serverError: ServerError) -> UserFacingIssue {
        let description = (serverError.errorDescription ?? "").lowercased()
        if description.contains("mlx") || description.contains("narration") && description.contains("unavailable") {
            return UserFacingIssue.from(
                code: "narration_unavailable",
                message: serverError.errorDescription,
                detail: serverError.errorDescription,
                retryAction: .narration
            )
        }
        return serverError.userFacingIssue(retryAction: .narration)
    }

    @concurrent
    private static func cacheDirectory(for request: NarrationRequest, in root: URL) async -> URL? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard !Task.isCancelled, let payload = try? encoder.encode(request) else {
            return nil
        }
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: digest, directoryHint: .isDirectory)
    }

    @concurrent
    private static func loadCachedNarration(
        in directory: URL?,
        itemID: String
    ) async -> (audioData: Data, timeline: NarrationTimeline)? {
        guard !Task.isCancelled, let directory else {
            return nil
        }
        let audioURL = directory.appending(path: "audio.wav")
        let timelineURL = directory.appending(path: "timeline.json")
        guard let timelineData = try? Data(contentsOf: timelineURL),
              let decodedTimeline = try? JSONDecoder().decode(NarrationTimeline.self, from: timelineData),
              decodedTimeline.itemID == itemID,
              !Task.isCancelled,
              let audioData = try? Data(contentsOf: audioURL),
              !audioData.isEmpty else {
            return nil
        }
        return (audioData, decodedTimeline)
    }

    @concurrent
    private static func saveCachedNarration(
        audioData: Data,
        narrationTimeline: NarrationTimeline,
        in directory: URL?
    ) async {
        guard !Task.isCancelled, let directory else {
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let timelineData = try JSONEncoder().encode(narrationTimeline)
            try audioData.write(to: directory.appending(path: "audio.wav"), options: .atomic)
            try timelineData.write(to: directory.appending(path: "timeline.json"), options: .atomic)
        } catch {
            return
        }
    }
}

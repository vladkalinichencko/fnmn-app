import AVFoundation
import Foundation
import Observation
import REEDCore

@MainActor
protocol NarrationAudioEngine: AnyObject {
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
final class AVAudioPlayerEngine: NarrationAudioEngine {
    private var player: AVAudioPlayer?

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
        player.play()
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
    struct StartParameters: Equatable {
        let itemID: String
        let title: String
        let blocks: [NarrationBlock]
        let startPiece: Int?
    }

    private(set) var state = NarrationState()
    private(set) var timeline: NarrationTimeline?
    @ObservationIgnored var onActivePieceChanged: ((Int) -> Void)?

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
    @ObservationIgnored private var lastRequest: StartParameters?

    init(
        server: ServerLink,
        cacheRoot: URL = AudioNarrationPlayer.defaultCacheRoot,
        engine: (any NarrationAudioEngine)? = nil,
        pollStep: Duration = .seconds(1),
        tickInterval: Duration = .milliseconds(150)
    ) {
        self.server = server
        self.cacheRoot = cacheRoot
        self.engine = engine ?? AVAudioPlayerEngine()
        self.pollStep = pollStep
        self.tickInterval = tickInterval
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

    func cacheDirectory(for itemID: String) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let sanitized = itemID.unicodeScalars.map { scalar in
            allowed.contains(scalar) ? String(scalar) : "-"
        }.joined()
        let folderName = sanitized.isEmpty ? "item" : sanitized
        return cacheRoot.appending(path: folderName)
    }

    func start(
        itemID: String,
        title: String,
        blocks: [NarrationBlock],
        startPiece: Int? = nil
    ) {
        lastRequest = StartParameters(
            itemID: itemID,
            title: title,
            blocks: blocks,
            startPiece: startPiece
        )

        activeTask?.cancel()
        activeTask = nil
        stopTicking()
        engine.stop()
        timeline = nil
        lastReportedPiece = nil

        let requestID = state.requestID + 1
        apply(.start(requestID: requestID))

        activeTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            await self.loadAndPlay(
                requestID: requestID,
                itemID: itemID,
                title: title,
                blocks: blocks,
                startPiece: startPiece
            )
        }
    }

    func retry() {
        guard let lastRequest else {
            return
        }
        start(
            itemID: lastRequest.itemID,
            title: lastRequest.title,
            blocks: lastRequest.blocks,
            startPiece: lastRequest.startPiece
        )
    }

    func togglePlayPause() {
        switch state.phase {
        case .playing:
            engine.pause()
            stopTicking()
            apply(.pause)
        case let .paused(_, currentTime, duration, _):
            let resumeTime = duration > 0 && currentTime >= duration - 0.1 ? 0 : currentTime
            engine.play(at: resumeTime, rate: state.rate)
            apply(.resume)
            startTicking()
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
        lastReportedPiece = nil
        apply(.stop)
    }

    func pollTickOnce() {
        guard case .playing = state.phase else {
            return
        }
        let duration = max(engine.duration, timeline?.duration ?? 0)
        let currentTime = engine.currentTime
        if !engine.isPlaying {
            stopTicking()
            apply(.finished(duration: duration))
            return
        }
        let activePiece = timeline?.segment(at: currentTime)?.piece ?? state.phase.activePiece ?? 0
        apply(.tick(piece: activePiece, currentTime: currentTime, duration: duration))
        notifyPieceIfChanged(activePiece)
    }

    private func loadAndPlay(
        requestID: Int,
        itemID: String,
        title: String,
        blocks: [NarrationBlock],
        startPiece: Int?
    ) async {
        if let cached = loadCachedNarration(for: itemID) {
            guard !Task.isCancelled, state.requestID == requestID else {
                return
            }
            beginPlayback(
                requestID: requestID,
                audioData: cached.audioData,
                narrationTimeline: cached.timeline,
                startPiece: startPiece
            )
            return
        }

        guard !blocks.isEmpty else {
            let issue = UserFacingIssue.from(
                code: "empty_document",
                message: "No readable text was found to narrate.",
                detail: "Narration blocks were empty for \(itemID).",
                retryAction: nil
            )
            apply(.failed(requestID: requestID, issue))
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
                itemID: itemID,
                title: title,
                blocks: blocks,
                voice: nil,
                connection: connection
            )
            guard !Task.isCancelled, state.requestID == requestID else {
                return
            }

            apply(
                .progress(
                    requestID: requestID,
                    stage: "Waiting for the server",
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
            let audioData = try await server.port.narrationAudio(jobID: jobID, connection: connection)

            guard !Task.isCancelled, state.requestID == requestID else {
                return
            }

            saveCachedNarration(audioData: audioData, narrationTimeline: fetchedTimeline, for: itemID)
            beginPlayback(
                requestID: requestID,
                audioData: audioData,
                narrationTimeline: fetchedTimeline,
                startPiece: startPiece
            )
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
        let duration = max(engine.duration, narrationTimeline.duration)
        let initialSegment = startPiece.flatMap { narrationTimeline.segment(forPiece: $0) }
            ?? narrationTimeline.segments.first
        let initialTime = min(max(initialSegment?.start ?? 0, 0), duration)
        let initialPiece = initialSegment?.piece ?? startPiece ?? 0

        engine.play(at: initialTime, rate: state.rate)
        apply(
            .ready(
                requestID: requestID,
                piece: initialPiece,
                currentTime: initialTime,
                duration: duration
            )
        )
        notifyPieceIfChanged(initialPiece)
        startTicking()
    }

    private func seek(to targetTime: TimeInterval, duration: TimeInterval) {
        let clampedDuration = max(duration, 0)
        let clampedTime = min(max(targetTime, 0), clampedDuration)
        engine.seek(to: clampedTime)
        let targetPiece = timeline?.segment(at: clampedTime)?.piece ?? state.phase.activePiece ?? 0
        apply(.seek(piece: targetPiece, time: clampedTime, duration: clampedDuration))
        notifyPieceIfChanged(targetPiece)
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

    private func loadCachedNarration(for itemID: String) -> (audioData: Data, timeline: NarrationTimeline)? {
        let directory = cacheDirectory(for: itemID)
        let audioURL = directory.appending(path: "audio.wav")
        let timelineURL = directory.appending(path: "timeline.json")
        guard let audioData = try? Data(contentsOf: audioURL),
              !audioData.isEmpty,
              let timelineData = try? Data(contentsOf: timelineURL),
              let decodedTimeline = try? JSONDecoder().decode(NarrationTimeline.self, from: timelineData),
              decodedTimeline.itemID == itemID else {
            return nil
        }
        return (audioData, decodedTimeline)
    }

    private func saveCachedNarration(
        audioData: Data,
        narrationTimeline: NarrationTimeline,
        for itemID: String
    ) {
        let directory = cacheDirectory(for: itemID)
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

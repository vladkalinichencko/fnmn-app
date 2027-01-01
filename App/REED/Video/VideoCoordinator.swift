import CorePrimitives
import REEDCore
import SwiftUI

struct VideoState: Equatable {
    var activeIndex: Int
    var transcript = TranscriptPosition.synced
    var pendingSeek: VideoSeek?
    var seekFence = EpochFence()
    var embed = EmbedPhase.loading
    var embedRetryToken = 0
    var seekError: UserFacingIssue?
    var showsCaptions = true
    var aspectRatio: CGFloat?

    var seekTo: Double? {
        pendingSeek?.seconds
    }

    func pinnedCue(in cues: [VideoCue]) -> String? {
        switch transcript {
        case .synced:
            cues.indices.contains(activeIndex) ? cues[activeIndex].id : nil
        case let .browsing(cueID):
            cueID
        case let .noting(cueIndex):
            cues.indices.contains(cueIndex) ? cues[cueIndex].id : nil
        }
    }
}

enum VideoAction {
    case plate(PlateAction)
    case played(Double)
    case paused
    case jumped(toCue: Int)
    case seekCompleted(id: Int)
    case seekFailed(id: Int, message: String)
    case scrolledByHand
    case resumeFollowing
    case pinned(String?)
    case embed(EmbedPhase)
    case retryEmbed
    case showCaptions(Bool)
    case aspectRatio(CGFloat)
    case left
}

func videoReduce(_ state: VideoState, _ action: VideoAction, cues: [VideoCue]) -> VideoState {
    var nextState = state

    func applyTranscript(_ transcriptAction: VideoTranscript.Action) {
        var transcriptState = VideoTranscript.State(
            activeIndex: nextState.activeIndex,
            transcript: nextState.transcript,
            showsCaptions: nextState.showsCaptions
        )
        VideoTranscript.reduce(&transcriptState, action: transcriptAction)
        nextState.activeIndex = transcriptState.activeIndex
        nextState.transcript = transcriptState.transcript
        nextState.showsCaptions = transcriptState.showsCaptions
    }

    @discardableResult
    func applySeek(_ seekAction: VideoSeeking.Action) -> Double? {
        var seekState = VideoSeeking.State(
            pendingSeek: nextState.pendingSeek,
            seekFence: nextState.seekFence,
            seekError: nextState.seekError
        )
        let reachedSeconds = VideoSeeking.reduceWithCompletedSeconds(&seekState, action: seekAction)
        nextState.pendingSeek = seekState.pendingSeek
        nextState.seekFence = seekState.seekFence
        nextState.seekError = seekState.seekError
        return reachedSeconds
    }

    func applyEmbed(_ embedAction: VideoEmbed.Action) {
        var embedState = VideoEmbed.State(
            embed: nextState.embed,
            embedRetryToken: nextState.embedRetryToken,
            aspectRatio: nextState.aspectRatio
        )
        VideoEmbed.reduce(&embedState, action: embedAction)
        nextState.embed = embedState.embed
        nextState.embedRetryToken = embedState.embedRetryToken
        nextState.aspectRatio = embedState.aspectRatio
    }

    switch action {
    case let .played(playbackSeconds):
        guard nextState.pendingSeek == nil else {
            return nextState
        }
        applyTranscript(.followPlayback(seconds: playbackSeconds, cues: cues))

    case let .plate(plateAction):
        applyTranscript(.plate(plateAction, cueCount: cues.count))

    case let .jumped(cueIndex):
        guard cues.indices.contains(cueIndex) else {
            return state
        }
        applyTranscript(.syncTo(cueIndex: cueIndex))
        applySeek(.start(seconds: cues[cueIndex].startSeconds))

    case let .seekCompleted(seekID):
        if let reachedSeconds = applySeek(.completed(id: seekID)) {
            applyTranscript(.syncTo(cueIndex: activeCue(in: cues, at: reachedSeconds)))
        }

    case let .seekFailed(seekID, message):
        applySeek(.failed(id: seekID, message: message))

    case .scrolledByHand:
        applyTranscript(.scrolledByHand(pinnedCue: state.pinnedCue(in: cues)))

    case .resumeFollowing:
        applyTranscript(.resumeFollowing)

    case let .pinned(cueID):
        applyTranscript(.pinned(cueID))

    case let .embed(phase):
        applyEmbed(.phase(phase))
        if case .failed = phase {
            applySeek(.cancel(clearError: false))
        }

    case .retryEmbed:
        applyEmbed(.retry)
        applySeek(.cancel(clearError: true))

    case let .showCaptions(shows):
        applyTranscript(.showCaptions(shows))

    case let .aspectRatio(rawRatio):
        applyEmbed(.aspectRatio(rawRatio))

    case .paused:
        break

    case .left:
        applySeek(.cancel(clearError: false))
    }

    return nextState
}

func activeCue(in cues: [VideoCue], at seconds: Double) -> Int {
    TimelineSync.activeIndex(in: cues, at: seconds, tolerance: 0.05) { $0.startSeconds }
}

@MainActor @Observable
final class VideoCoordinator {
    let package: ImportPackage
    let cues: [VideoCue]
    let start: Double
    private(set) var state: VideoState
    private(set) var downloading: URL?
    private(set) var downloadIssue: UserFacingIssue?
    var downloadRetryToken = 0

    func download(_ file: URL) async {
        downloadIssue = nil
        downloading = file
        defer {
            if downloading == file {
                downloading = nil
            }
        }
        do {
            try await CloudFolder.download(file, timeout: .seconds(1800))
        } catch {
            if !Task.isCancelled {
                downloadIssue = UserFacingIssue.from(error: error, retryAction: .videoLoad)
            }
        }
    }
    @ObservationIgnored private let library: LibraryModel
    @ObservationIgnored private var currentSeconds: Double
    @ObservationIgnored private var savedSeconds: Double
    @ObservationIgnored private var savedAt = Date.distantPast
    @ObservationIgnored private let resumeFollowing = LatestTask()

    init(package: ImportPackage, library: LibraryModel, startSeconds: Double) {
        self.package = package
        self.library = library
        var builtCues: [VideoCue] = []
        for block in package.blocks {
            guard block.kind == .transcript, let cueStartSeconds = block.startSeconds else {
                continue
            }
            let cueText = block.html.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cueText.isEmpty else {
                continue
            }
            builtCues.append(
                VideoCue(
                    id: block.id,
                    index: builtCues.count,
                    startSeconds: cueStartSeconds,
                    text: cueText
                )
            )
        }
        cues = builtCues

        start = startSeconds
        currentSeconds = startSeconds
        savedSeconds = startSeconds

        let initialIndex = activeCue(in: cues, at: startSeconds)
        state = VideoState(activeIndex: initialIndex)
    }

    var pinnedCue: String? {
        state.pinnedCue(in: cues)
    }

    var plateMode: PlateMode {
        state.transcript.plateMode
    }

    func send(_ action: VideoAction) {
        let previousSeek = state.pendingSeek
        let nextState = videoReduce(state, action, cues: cues)
        if nextState != state {
            state = nextState
        }
        perform(action, previousSeek: previousSeek)
    }

    func binding<Value>(
        _ value: KeyPath<VideoState, Value>,
        send action: @escaping (Value) -> VideoAction
    ) -> Binding<Value> {
        Binding(
            get: { self.state[keyPath: value] },
            set: { self.send(action($0)) }
        )
    }

    private func perform(_ action: VideoAction, previousSeek: VideoSeek?) {
        switch action {
        case let .played(playbackSeconds):
            currentSeconds = playbackSeconds
            save(force: false)
        case .seekCompleted:
            guard let previousSeek, state.pendingSeek == nil else {
                return
            }
            currentSeconds = previousSeek.seconds
            save(force: true)
        case .paused:
            save(force: true)
        case .plate(.note):
            resumeFollowing.cancel()
        case .jumped:
            resumeFollowing.cancel()
        case .scrolledByHand:
            guard case .browsing = state.transcript else {
                return
            }
            resumeFollowing.schedule(after: .seconds(5)) { [weak self] in
                self?.send(.resumeFollowing)
            }
        case .left:
            resumeFollowing.cancel()
            save(force: true)
            Task {
                await library.saveProgress()
            }
        case .plate(.done), .seekFailed, .resumeFollowing, .pinned, .embed, .retryEmbed, .showCaptions, .aspectRatio:
            break
        }
    }

    private func save(force: Bool) {
        let hasElapsedSaveInterval = Date.now.timeIntervalSince(savedAt) >= 2
        let hasMovedEnough = abs(currentSeconds - savedSeconds) > 0.01
        guard force || hasElapsedSaveInterval, hasMovedEnough else {
            return
        }

        savedAt = .now
        savedSeconds = currentSeconds

        let blockID = package.blocks.first { $0.kind == .video }?.id ?? package.material.id
        let progress = cues.isEmpty ? 0 : Double(state.activeIndex + 1) / Double(cues.count)
        library.apply(
            .savePosition(
                ReadingPosition(blockID: blockID, videoSeconds: currentSeconds),
                itemID: package.material.id,
                progress: progress
            )
        )
    }
}

extension VideoCoordinator: PlateHost {
    func plateTarget(for blockIndex: Int) -> AnnotationTarget {
        if cues.indices.contains(blockIndex) {
            return cues[blockIndex].target(in: package.material.id)
        }
        return AnnotationTarget(materialID: package.material.id, piece: blockIndex, text: "")
    }

    func sendPlate(_ action: PlateAction) {
        send(.plate(action))
    }
}

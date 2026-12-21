import REEDCore
import SwiftUI

struct VideoCue: Identifiable, Equatable {
    let id: String
    let index: Int
    let startSeconds: Double
    let text: String

    init(id: String, index: Int = 0, startSeconds: Double, text: String) {
        self.id = id
        self.index = index
        self.startSeconds = startSeconds
        self.text = text
    }

    func target(in itemID: String) -> AnnotationTarget {
        AnnotationTarget(
            materialID: itemID,
            piece: index,
            text: text,
            seconds: startSeconds
        )
    }

    func link(in itemID: String) -> URL {
        URL(string: "reed://item")!.appending(queryItems: [
            URLQueryItem(name: "id", value: itemID),
            URLQueryItem(name: "seconds", value: String(startSeconds))
        ])
    }
}

struct VideoSeek: Equatable {
    let id: Int
    let seconds: Double
}

enum EmbedPhase: Equatable {
    case loading
    case ready
    case failed(String)

    var issue: UserFacingIssue? {
        guard case let .failed(message) = self else {
            return nil
        }
        return UserFacingIssue.from(
            code: "video_embed_failed",
            message: message,
            detail: message,
            retryAction: .videoLoad
        )
    }
}

enum VideoSource: Equatable {
    case local(URL)
    case coming(URL)
    case embed

    static func of(original: URL?, downloading: URL?, onDevice: (URL) -> Bool) -> VideoSource {
        guard let original else {
            return .embed
        }
        guard downloading != original, onDevice(original) else {
            return .coming(original)
        }
        return .local(original)
    }
}

struct VideoState: Equatable {
    var activeIndex: Int
    var pinnedCue: String?
    var followsCaptions = true
    var pendingSeek: VideoSeek?
    var nextSeekID = 1
    var embed = EmbedPhase.loading
    var embedRetryToken = 0
    var seekError: UserFacingIssue?
    var showsCaptions = true

    var seekTo: Double? {
        pendingSeek?.seconds
    }
}

enum VideoAction {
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
    case left
}

private extension VideoAction {
    var movesTheLine: Bool {
        switch self {
        case .played, .seekCompleted: true
        default: false
        }
    }
}

func videoReduce(_ state: VideoState, _ action: VideoAction, cues: [VideoCue]) -> VideoState {
    var nextState = state

    switch action {
    case let .played(playbackSeconds):
        let cueIndex = activeCue(in: cues, at: playbackSeconds)
        guard cueIndex != nextState.activeIndex else {
            return nextState
        }
        nextState.activeIndex = cueIndex
        if nextState.followsCaptions, cues.indices.contains(cueIndex) {
            nextState.pinnedCue = cues[cueIndex].id
        }
    case let .jumped(cueIndex):
        guard cues.indices.contains(cueIndex) else {
            return state
        }
        nextState.pendingSeek = VideoSeek(id: nextState.nextSeekID, seconds: cues[cueIndex].startSeconds)
        nextState.nextSeekID += 1
        nextState.seekError = nil
    case let .seekCompleted(seekID):
        if let seek = state.pendingSeek, seek.id == seekID {
            nextState.pendingSeek = nil
            nextState.activeIndex = activeCue(in: cues, at: seek.seconds)
            nextState.followsCaptions = true
            nextState.pinnedCue = cues[nextState.activeIndex].id
        }
    case let .seekFailed(seekID, message):
        if nextState.pendingSeek?.id == seekID {
            nextState.pendingSeek = nil
            nextState.seekError = UserFacingIssue.from(
                code: "video_seek_failed",
                message: "Could not jump to that timestamp.",
                detail: message,
                retryAction: .videoLoad
            )
        }
    case .scrolledByHand:
        nextState.followsCaptions = false
    case .resumeFollowing:
        nextState.followsCaptions = true
    case let .pinned(cueID):
        nextState.pinnedCue = cueID
    case let .embed(phase):
        nextState.embed = phase
        if case .failed = phase {
            nextState.pendingSeek = nil
        }
    case .retryEmbed:
        nextState.pendingSeek = nil
        nextState.embed = .loading
        nextState.seekError = nil
        nextState.embedRetryToken += 1
    case let .showCaptions(shows):
        nextState.showsCaptions = shows
    case .paused:
        break
    case .left:
        nextState.pendingSeek = nil
    }

    return nextState
}

func activeCue(in cues: [VideoCue], at seconds: Double) -> Int {
    var lowIndex = 0
    var highIndex = cues.count

    while lowIndex < highIndex {
        let middleIndex = (lowIndex + highIndex) / 2
        if cues[middleIndex].startSeconds <= seconds + 0.05 {
            lowIndex = middleIndex + 1
        } else {
            highIndex = middleIndex
        }
    }

    return max(lowIndex - 1, 0)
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
    @ObservationIgnored private var resumeFollowingTask: Task<Void, Never>?

    private static let followAnimation = Animation.snappy(duration: 0.3)

    init(package: ImportPackage, library: LibraryModel, startSeconds: Double? = nil) {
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

        let initialSeconds = startSeconds ?? library.position(of: package.material.id)?.videoSeconds ?? 0
        start = initialSeconds
        currentSeconds = initialSeconds
        savedSeconds = initialSeconds

        let initialIndex = activeCue(in: cues, at: initialSeconds)
        let initialPinnedCue = cues.indices.contains(initialIndex) ? cues[initialIndex].id : nil
        state = VideoState(activeIndex: initialIndex, pinnedCue: initialPinnedCue)
    }

    func send(_ action: VideoAction) {
        let previousSeek = state.pendingSeek
        let nextState = videoReduce(state, action, cues: cues)
        if nextState != state {
            if action.movesTheLine {
                withAnimation(Self.followAnimation) {
                    state = nextState
                }
            } else {
                state = nextState
            }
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
        case .scrolledByHand:
            resumeFollowingTask?.cancel()
            resumeFollowingTask = Task {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else {
                    return
                }
                send(.resumeFollowing)
            }
        case .left:
            resumeFollowingTask?.cancel()
            save(force: true)
            Task {
                await library.saveProgress()
            }
        case .jumped, .seekFailed, .resumeFollowing, .pinned, .embed, .retryEmbed, .showCaptions:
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

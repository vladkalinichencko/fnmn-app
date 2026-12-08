import REEDCore
import SwiftUI

struct VideoCue: Identifiable, Equatable {
    let id: String
    let startSeconds: Double
    let text: String
}

enum EmbedPhase: Equatable {
    case loading
    case ready
    case failed(String)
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
    var seekTo: Double?
    var embed = EmbedPhase.loading
    var showsCaptions = true
}

enum VideoAction {
    case played(Double)
    case paused
    case jumped(toCue: Int)
    case seekDone
    case scrolledByHand
    case resumeFollowing
    case pinned(String?)
    case embed(EmbedPhase)
    case showCaptions(Bool)
    case left
}

private extension VideoAction {
    var movesTheLine: Bool {
        switch self {
        case .played, .jumped: true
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
        nextState.activeIndex = cueIndex
        nextState.seekTo = cues[cueIndex].startSeconds
        nextState.followsCaptions = true
        nextState.pinnedCue = cues[cueIndex].id
    case .seekDone:
        nextState.seekTo = nil
    case .scrolledByHand:
        nextState.followsCaptions = false
    case .resumeFollowing:
        nextState.followsCaptions = true
    case let .pinned(cueID):
        nextState.pinnedCue = cueID
    case let .embed(phase):
        nextState.embed = phase
        if case .failed = phase {
            nextState.seekTo = nil
        }
    case let .showCaptions(shows):
        nextState.showsCaptions = shows
    case .paused:
        break
    case .left:
        nextState.seekTo = nil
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
    @ObservationIgnored private let library: LibraryModel
    @ObservationIgnored private var currentSeconds: Double
    @ObservationIgnored private var savedSeconds: Double
    @ObservationIgnored private var savedAt = Date.distantPast
    @ObservationIgnored private var resumeFollowingTask: Task<Void, Never>?

    private static let followAnimation = Animation.snappy(duration: 0.3)

    init(package: ImportPackage, library: LibraryModel, startSeconds: Double? = nil) {
        self.package = package
        self.library = library
        cues = package.blocks.compactMap { block in
            guard block.kind == .transcript, let cueStartSeconds = block.startSeconds else {
                return nil
            }
            let cueText = block.html.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cueText.isEmpty else {
                return nil
            }
            return VideoCue(id: block.id, startSeconds: cueStartSeconds, text: cueText)
        }

        let initialSeconds = startSeconds ?? library.position(of: package.material.id)?.videoSeconds ?? 0
        start = initialSeconds
        currentSeconds = initialSeconds
        savedSeconds = initialSeconds

        let initialIndex = activeCue(in: cues, at: initialSeconds)
        let initialPinnedCue = cues.indices.contains(initialIndex) ? cues[initialIndex].id : nil
        state = VideoState(activeIndex: initialIndex, pinnedCue: initialPinnedCue)
    }

    func send(_ action: VideoAction) {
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
        perform(action)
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

    private func perform(_ action: VideoAction) {
        switch action {
        case let .played(playbackSeconds):
            currentSeconds = playbackSeconds
            save(force: false)
        case let .jumped(cueIndex):
            guard cues.indices.contains(cueIndex) else {
                return
            }
            currentSeconds = cues[cueIndex].startSeconds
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
            Task { await library.saveProgress() }
        case .seekDone, .resumeFollowing, .pinned, .embed, .showCaptions:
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

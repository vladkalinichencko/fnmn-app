import CorePrimitives
import REEDCore
import SwiftUI

struct VideoCue: Identifiable, Equatable {
    let id: String
    let index: Int
    let startSeconds: Double
    let text: String
    let formattedTime: String

    init(id: String, index: Int = 0, startSeconds: Double, text: String) {
        self.id = id
        self.index = index
        self.startSeconds = startSeconds
        self.text = text
        self.formattedTime = Self.formatTime(startSeconds)
    }

    private static func formatTime(_ seconds: Double) -> String {
        let totalSeconds = max(Int(seconds.rounded(.down)), 0)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let remainingSeconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        }
        return String(format: "%d:%02d", minutes, remainingSeconds)
    }

    func target(in itemID: String) -> AnnotationTarget {
        AnnotationTarget(
            materialID: itemID,
            piece: index,
            text: text,
            seconds: startSeconds
        )
    }
}

struct VideoSeek: Equatable {
    let id: Int
    let seconds: Double
}

enum TranscriptPosition: Equatable {
    case synced
    case browsing(String?)
    case noting(Int)

    var plateMode: PlateMode {
        if case let .noting(cueIndex) = self {
            return .noting(cueIndex)
        }
        return .reading
    }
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

struct VideoStageLayout: Equatable {
    static let defaultAspectRatio: CGFloat = 16.0 / 9.0

    let isSideBySide: Bool
    let stageColumnWidth: CGFloat
    let captionsColumnWidth: CGFloat
    let stageSize: CGSize
    let portraitHeaderHeight: CGFloat

    static func normalizedAspectRatio(_ rawRatio: CGFloat?) -> CGFloat {
        guard let rawRatio, rawRatio.isFinite, rawRatio > 0 else {
            return defaultAspectRatio
        }
        return rawRatio
    }

    static func fit(aspectRatio: CGFloat, in bounds: CGSize) -> CGSize {
        let safeWidth = max(bounds.width, 0)
        let safeHeight = max(bounds.height, 0)
        guard safeWidth > 0, safeHeight > 0 else {
            return .zero
        }

        let ratio = normalizedAspectRatio(aspectRatio)
        let widthFromHeight = safeHeight * ratio
        if widthFromHeight <= safeWidth {
            return CGSize(width: widthFromHeight, height: safeHeight)
        }
        return CGSize(width: safeWidth, height: safeWidth / ratio)
    }

    static func compute(
        containerSize: CGSize,
        aspectRatio: CGFloat?,
        showsCaptions: Bool,
        gutter: CGFloat
    ) -> VideoStageLayout {
        let width = max(containerSize.width, 0)
        let height = max(containerSize.height, 0)
        let safeGutter = max(gutter, 0)
        let padding = safeGutter * 2
        let ratio = normalizedAspectRatio(aspectRatio)
        let isSideBySide = width > height

        if isSideBySide {
            let maxStageColumnWidth = showsCaptions ? width * 0.58 : width
            let maxStageBounds = CGSize(
                width: max(maxStageColumnWidth - padding, 0),
                height: max(height - padding, 0)
            )
            let fittedSize = fit(aspectRatio: ratio, in: maxStageBounds)
            let stageColumnWidth: CGFloat
            let captionsColumnWidth: CGFloat
            if showsCaptions {
                let idealColumnWidth = min(maxStageColumnWidth, fittedSize.width + padding)
                stageColumnWidth = min(max(idealColumnWidth, 0), width)
                captionsColumnWidth = max(width - stageColumnWidth, 0)
            } else {
                stageColumnWidth = width
                captionsColumnWidth = 0
            }
            return VideoStageLayout(
                isSideBySide: true,
                stageColumnWidth: stageColumnWidth,
                captionsColumnWidth: captionsColumnWidth,
                stageSize: fittedSize,
                portraitHeaderHeight: 0
            )
        }

        let maxStageHeight = showsCaptions ? height * 0.55 : max(height - padding, 0)
        let maxStageBounds = CGSize(
            width: max(width - padding, 0),
            height: max(maxStageHeight, 0)
        )
        let fittedSize = fit(aspectRatio: ratio, in: maxStageBounds)
        return VideoStageLayout(
            isSideBySide: false,
            stageColumnWidth: width,
            captionsColumnWidth: showsCaptions ? width : 0,
            stageSize: fittedSize,
            portraitHeaderHeight: fittedSize.height
        )
    }
}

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

    switch action {
    case let .played(playbackSeconds):
        guard nextState.pendingSeek == nil else {
            return nextState
        }
        let cueIndex = activeCue(in: cues, at: playbackSeconds)
        guard cueIndex != nextState.activeIndex else {
            return nextState
        }
        nextState.activeIndex = cueIndex
    case let .plate(action):
        switch action {
        case let .note(cueIndex):
            guard cues.indices.contains(cueIndex) else {
                return state
            }
            nextState.transcript = .noting(cueIndex)
        case .done:
            if case .noting = nextState.transcript {
                nextState.transcript = .synced
            }
        }
    case let .jumped(cueIndex):
        guard cues.indices.contains(cueIndex) else {
            return state
        }
        nextState.activeIndex = cueIndex
        nextState.transcript = .synced
        nextState.pendingSeek = VideoSeek(id: nextState.seekFence.next(), seconds: cues[cueIndex].startSeconds)
        nextState.seekError = nil
    case let .seekCompleted(seekID):
        if let seek = state.pendingSeek, seek.id == seekID {
            nextState.pendingSeek = nil
            nextState.activeIndex = activeCue(in: cues, at: seek.seconds)
            nextState.transcript = .synced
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
        if case .noting = nextState.transcript {
            return nextState
        }
        nextState.transcript = .browsing(state.pinnedCue(in: cues))
    case .resumeFollowing:
        if case .browsing = nextState.transcript {
            nextState.transcript = .synced
        }
    case let .pinned(cueID):
        if case .browsing = nextState.transcript {
            nextState.transcript = .browsing(cueID)
        }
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
        nextState.transcript = .synced
        nextState.showsCaptions = shows
    case let .aspectRatio(rawRatio):
        guard rawRatio.isFinite, rawRatio > 0 else {
            return nextState
        }
        if let currentRatio = nextState.aspectRatio, abs(currentRatio - rawRatio) <= 0.005 {
            return nextState
        }
        nextState.aspectRatio = rawRatio
    case .paused:
        break
    case .left:
        nextState.pendingSeek = nil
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
    @ObservationIgnored private var resumeFollowingTask: Task<Void, Never>?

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
            resumeFollowingTask?.cancel()
        case .jumped:
            resumeFollowingTask?.cancel()
        case .scrolledByHand:
            guard case .browsing = state.transcript else {
                return
            }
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

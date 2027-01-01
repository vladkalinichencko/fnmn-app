import CoreGraphics
import Foundation
import REEDCore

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

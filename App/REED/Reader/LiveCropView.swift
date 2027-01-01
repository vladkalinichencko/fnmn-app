import REEDCore
import REEDDesignSystem
import SwiftUI

enum CropPhase: Equatable {
    case loading
    case shown(CGFloat)
    case failed(String, source: URL?)

    @MainActor
    @ViewBuilder
    func notice(openURL: OpenURLAction) -> some View {
        switch self {
        case .loading:
            REEDLoadingView()
        case .shown:
            EmptyView()
        case let .failed(message, source):
            REEDStateMessage(
                "Interactive View Unavailable",
                systemImage: "exclamationmark.triangle",
                message: message,
                placement: .embedded
            ) {
                if let source {
                    Button("Open Original", systemImage: "arrow.up.right") {
                        openURL(source)
                    }
                    .reedSystemButton(prominent: true)
                }
            }
        }
    }
}

struct LiveCropView: View {
    let url: URL
    let selector: String?
    @Environment(\.openURL) private var openURL
    @State private var phase = CropPhase.loading
    private static var shownHeights: [String: CGFloat] = [:]
    private static var shownHeightOrder: [String] = []
    static let maxCachedHeights = 200

    static func cacheHeight(_ value: CGFloat, for key: String) {
        if shownHeights[key] == nil {
            shownHeightOrder.append(key)
        }
        shownHeights[key] = value
        while shownHeightOrder.count > maxCachedHeights {
            let evictedKey = shownHeightOrder.removeFirst()
            shownHeights.removeValue(forKey: evictedKey)
        }
    }

    static func cachedHeight(for key: String) -> CGFloat? {
        shownHeights[key]
    }

    static func clearHeightCache() {
        shownHeights.removeAll()
        shownHeightOrder.removeAll()
    }

    var body: some View {
        ZStack {
            LiveCropWebView(url: url, selector: selector, phase: $phase)
                .frame(height: height ?? 0)
                .opacity(isShown ? 1 : 0)

            phase.notice(openURL: openURL)
        }
        .frame(height: height)
        .clipShape(.rect(cornerRadius: REEDRadius.plate, style: .continuous))
        .reedSurface(.plate(cornerRadius: REEDRadius.plate))
        .onChange(of: phase) {
            if case let .shown(measuredHeight) = phase {
                Self.cacheHeight(measuredHeight, for: cacheKey)
            }
        }
    }

    private var cacheKey: String {
        url.absoluteString + "#" + (selector ?? "")
    }

    private var isShown: Bool {
        if case .shown = phase {
            return true
        }
        return false
    }

    private var height: CGFloat? {
        switch phase {
        case let .shown(measuredHeight):
            return max(measuredHeight, 44)
        case .loading:
            return Self.shownHeights[cacheKey].map { max($0, 44) } ?? REEDMetrics.embedHeight
        case .failed:
            return nil
        }
    }
}

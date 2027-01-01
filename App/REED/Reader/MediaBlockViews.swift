import REEDCore
import REEDDesignSystem
import SwiftUI

struct LeadImage: View {
    let url: URL

    var body: some View {
        FileImage(url: url, contentMode: .fill)
            .frame(maxWidth: .infinity, minHeight: 180, maxHeight: 260)
            .clipShape(.rect(cornerRadius: REEDRadius.tile, style: .continuous))
    }
}

struct StandaloneImage: View {
    let url: URL
    let alt: String

    var body: some View {
        FileImage(url: url, contentMode: .fit) { isLoading in
            if isLoading {
                REEDLoadingView()
                    .frame(height: REEDMetrics.embedHeight)
                    .reedSurface(.plate(cornerRadius: REEDRadius.plate))
            } else {
                REEDStateMessage(
                    alt.isEmpty ? "Image Unavailable" : alt,
                    systemImage: "photo",
                    placement: .embedded
                )
                .reedSurface(.plate(cornerRadius: REEDRadius.plate))
            }
        }
        .clipShape(.rect(cornerRadius: REEDRadius.plate, style: .continuous))
        .opensMedia(url)
    }
}

struct ArticleVideo: View {
    let url: URL
    var posterURL: URL?
    @State private var isPlaying = false
    @State private var poster = Poster.loading

    private enum Poster {
        case loading
        case frame(UIImage)
        case none
    }

    var body: some View {
        Group {
            if isPlaying {
                InlineVideoPlayer(url: url)
                    .aspectRatio(16 / 9, contentMode: .fit)
            } else {
                preview
            }
        }
        .clipShape(.rect(cornerRadius: REEDRadius.plate, style: .continuous))
        .reedSurface(.plate(cornerRadius: REEDRadius.plate))
    }

    private var preview: some View {
        Button {
            isPlaying = true
        } label: {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    posterView
                }
                .overlay {
                    if case .loading = poster, posterURL == nil {
                        EmptyView()
                    } else {
                        Image(systemName: "play.fill")
                            .font(.title)
                            .foregroundStyle(.white)
                            .padding(18)
                            .glassEffect(.regular, in: .circle)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .task(id: url) {
            guard posterURL == nil else {
                poster = .none
                return
            }
            guard url.isFileURL else {
                poster = .none
                return
            }
            poster = await VideoFrameLoader.firstFrame(of: url).map(Poster.frame) ?? .none
        }
    }

    @ViewBuilder
    private var posterView: some View {
        if let posterURL, posterURL.isFileURL {
            FileImage(url: posterURL, contentMode: .fill)
        } else {
            switch poster {
            case .loading:
                REEDLoadingView()
            case let .frame(frame):
                Image(uiImage: frame).resizable().scaledToFit()
            case .none:
                EmptyView()
            }
        }
    }
}

import AVKit
import REEDCore
import REEDDesignSystem
import SwiftUI
import UniformTypeIdentifiers

extension View {
    func opensMedia(_ url: URL) -> some View {
        modifier(MediaSource(url: url))
    }

    func presentsMedia(_ presenter: MediaPresenter) -> some View {
        modifier(MediaPresenterCover(presenter: presenter))
    }
}

private struct MediaSource: ViewModifier {
    let url: URL
    @Environment(\.mediaPresenter) private var presenter: MediaPresenter?
    @Environment(\.mediaZoom) private var zoomNamespace

    func body(content: Content) -> some View {
        if let presenter, let zoomNamespace {
            content
                .contentShape(.rect)
                .onTapGesture {
                    presenter.open(url)
                }
                .matchedTransitionSource(id: url, in: zoomNamespace)
        } else {
            content
        }
    }
}

private struct MediaPresenterCover: ViewModifier {
    @Bindable var presenter: MediaPresenter
    @Environment(\.mediaZoom) private var zoomNamespace

    func body(content: Content) -> some View {
        content.fullScreenCover(
            isPresented: Binding(
                get: { presenter.media != nil },
                set: { isPresented in
                    if !isPresented {
                        presenter.close()
                    }
                }
            )
        ) {
            if let mediaURL = presenter.media {
                if let zoomNamespace {
                    MediaViewer(url: mediaURL)
                        .navigationTransition(.zoom(sourceID: mediaURL, in: zoomNamespace))
                } else {
                    MediaViewer(url: mediaURL)
                }
            }
        }
    }
}

struct MediaViewer: View {
    let url: URL

    static func isVideo(_ url: URL) -> Bool {
        if ArticleBody.isPlayableVideoURL(url) {
            return true
        }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
    }

    var body: some View {
        NavigationStack {
            if Self.isVideo(url) {
                VideoViewer(url: url)
            } else {
                ImageViewer(url: url)
                    .id(url)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

private struct ImageViewer: View {
    let url: URL
    @State private var phase = Phase.loading
    @State private var attempt = 0

    private enum Phase {
        case loading
        case ready(UIImage)
        case failed
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch phase {
            case .loading:
                REEDLoadingView()
            case let .ready(image):
                ZoomingImage(image: image)
                    .ignoresSafeArea()
            case .failed:
                REEDStateMessage("Image Unavailable", systemImage: "photo") {
                    Button("Retry", systemImage: "arrow.clockwise") {
                        attempt += 1
                    }
                    .reedSystemButton(prominent: true)
                }
            }
        }
        .toolbar {
            if case let .ready(image) = phase {
                MediaToolbar(url: url) {
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                }
            } else {
                MediaToolbar(url: url, save: nil)
            }
        }
        .task(id: attempt) {
            phase = .loading
            let image = await ImageFiles.picture(at: url)
            guard !Task.isCancelled else {
                return
            }
            phase = image.map(Phase.ready) ?? .failed
        }
    }
}

private struct VideoViewer: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .background(Color.black.ignoresSafeArea())
            .toolbar {
                MediaToolbar(url: url) {
                    if url.isFileURL {
                        UISaveVideoAtPathToSavedPhotosAlbum(url.path, nil, nil, nil)
                    }
                }
            }
            .task {
                player = AVPlayer(url: url)
                player?.play()
            }
            .onDisappear {
                player?.pause()
            }
    }
}

private struct MediaToolbar: ToolbarContent {
    let url: URL
    let save: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(role: .close) {
                dismiss()
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let save {
                Button("Save to Photos", systemImage: "square.and.arrow.down", action: save)
            }
            ShareLink(item: url)
        }
    }
}

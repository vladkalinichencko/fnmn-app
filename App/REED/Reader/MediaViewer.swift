import AVKit
import REEDCore
import SwiftUI
import UniformTypeIdentifiers
import REEDDesignSystem

@Observable
final class MediaPresenter {
    var media: URL?

    func open(_ media: URL) {
        self.media = media
    }

    func close() {
        media = nil
    }
}

extension EnvironmentValues {
    @Entry var mediaZoom: Namespace.ID?
    @Entry var mediaPresenter: MediaPresenter?
}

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
                ContentUnavailableView {
                    Label("Image unavailable", systemImage: "photo")
                } actions: {
                    Button("Retry") {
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

private struct ZoomingImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomingImageView {
        ZoomingImageView(image: image)
    }

    func updateUIView(_ zoomingView: ZoomingImageView, context: Context) {
    }
}

final class ZoomingImageView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private var fittedBoundsSize = CGSize.zero

    init(image: UIImage) {
        super.init(frame: .zero)
        imageView.image = image
        addSubview(imageView)

        delegate = self
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast

        let doubleTapRecognizer = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
        doubleTapRecognizer.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTapRecognizer)
    }

    required init?(coder: NSCoder) {
        fatalError()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != fittedBoundsSize {
            fit()
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        center()
    }

    private func fit() {
        fittedBoundsSize = bounds.size
        guard let imageSize = imageView.image?.size,
              imageSize.width > 0,
              imageSize.height > 0,
              bounds.width > 0,
              bounds.height > 0 else {
            return
        }

        zoomScale = 1
        let fitScale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        imageView.frame = CGRect(
            x: 0,
            y: 0,
            width: imageSize.width * fitScale,
            height: imageSize.height * fitScale
        )
        contentSize = imageView.frame.size
        minimumZoomScale = 1
        maximumZoomScale = max(4, 2 / fitScale)
        center()
    }

    private func center() {
        let horizontalInset = max((bounds.width - contentSize.width) / 2, 0)
        let verticalInset = max((bounds.height - contentSize.height) / 2, 0)
        contentInset = UIEdgeInsets(
            top: verticalInset,
            left: horizontalInset,
            bottom: verticalInset,
            right: horizontalInset
        )
    }

    @objc private func toggleZoom(_ tapRecognizer: UITapGestureRecognizer) {
        guard zoomScale <= minimumZoomScale else {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }

        let tapPoint = tapRecognizer.location(in: imageView)
        let targetScale = min(maximumZoomScale, 3)
        let zoomTargetSize = CGSize(width: bounds.width / targetScale, height: bounds.height / targetScale)
        let zoomRect = CGRect(
            x: tapPoint.x - zoomTargetSize.width / 2,
            y: tapPoint.y - zoomTargetSize.height / 2,
            width: zoomTargetSize.width,
            height: zoomTargetSize.height
        )
        zoom(to: zoomRect, animated: true)
    }
}

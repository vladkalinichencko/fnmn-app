import SwiftUI
import UIKit

struct FileImage<Fallback: View>: View {
    let url: URL
    let contentMode: ContentMode
    let targetPointSize: CGSize?
    private let fallback: (_ isLoading: Bool) -> Fallback
    @Environment(\.displayScale) private var displayScale
    @State private var viewSize = CGSize.zero
    @State private var result: (url: URL, image: UIImage?)?

    init(
        url: URL,
        contentMode: ContentMode,
        targetPointSize: CGSize? = nil,
        @ViewBuilder fallback: @escaping (_ isLoading: Bool) -> Fallback = { _ in Color.clear }
    ) {
        self.url = url
        self.contentMode = contentMode
        self.targetPointSize = targetPointSize
        self.fallback = fallback
    }

    var body: some View {
        let base = Group {
            if contentMode == .fill {
                Color.clear.overlay {
                    picture
                }
            } else {
                picture.frame(maxWidth: .infinity)
            }
        }
        return Group {
            if targetPointSize != nil {
                base
            } else {
                base.onGeometryChange(for: CGSize.self) { proxy in
                    proxy.size
                } action: { measuredSize in
                    viewSize = measuredSize
                }
            }
        }
        .task(id: thumbnailRequest) {
            let request = thumbnailRequest
            guard request.pixels.width > 0, contentMode == .fit || request.pixels.height > 0 else {
                return
            }
            if ImageFiles.cachedPicture(at: request.url, covering: request.pixels, exactOnly: true) != nil {
                return
            }
            let loadedImage = await ImageFiles.picture(at: request.url, covering: request.pixels)
            guard !Task.isCancelled else {
                return
            }
            result = (request.url, loadedImage)
        }
    }

    private var effectivePointSize: CGSize {
        targetPointSize ?? viewSize
    }

    @ViewBuilder
    private var picture: some View {
        let measured = effectivePointSize
        let hasMeasuredSize = measured.width > 0 && (contentMode == .fit || measured.height > 0)
        let requestedPixels = hasMeasuredSize ? thumbnailRequest.pixels : nil
        let displayedImage: UIImage? = if let result, result.url == url {
            result.image
        } else {
            ImageFiles.cachedPicture(at: url, covering: requestedPixels)
        }
        if let image = displayedImage {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: contentMode)
                .frame(maxWidth: contentMode == .fit && url.isFileURL ? image.size.width : nil)
        } else {
            fallback(result?.url != url)
        }
    }

    private var thumbnailRequest: Request {
        func alignedPixels(_ points: CGFloat) -> CGFloat {
            ((points * displayScale) / 128).rounded(.up) * 128
        }

        let measured = effectivePointSize
        return Request(
            url: url,
            pixels: CGSize(
                width: alignedPixels(measured.width),
                height: contentMode == .fit ? 0 : alignedPixels(measured.height)
            )
        )
    }

    private struct Request: Equatable {
        let url: URL
        let pixels: CGSize
    }
}

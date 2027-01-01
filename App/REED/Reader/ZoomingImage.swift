import SwiftUI
import UIKit

struct ZoomingImage: UIViewRepresentable {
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

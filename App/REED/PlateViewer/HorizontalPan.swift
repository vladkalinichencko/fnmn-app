import SwiftUI
import UIKit

struct HorizontalPan: UIGestureRecognizerRepresentable {
    var starts: (_ translation: CGFloat) -> Bool = { _ in
        true
    }
    var allowed: (_ point: CGPoint) -> Bool = { _ in
        true
    }
    var changed: (CGFloat) -> Void
    var ended: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let panRecognizer = UIPanGestureRecognizer()
        panRecognizer.delegate = context.coordinator
        return panRecognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.starts = starts
        context.coordinator.allowed = allowed
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let horizontalTranslation = recognizer.translation(in: recognizer.view).x

        switch recognizer.state {
        case .began, .changed:
            changed(horizontalTranslation)
        case .ended:
            ended(horizontalTranslation, recognizer.velocity(in: recognizer.view).x)
        case .cancelled, .failed:
            ended(0, 0)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var starts: (CGFloat) -> Bool = { _ in
            true
        }
        var allowed: (CGPoint) -> Bool = { _ in
            true
        }
        private static let backEdge: CGFloat = 24

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let panRecognizer = recognizer as? UIPanGestureRecognizer,
                  let hostView = panRecognizer.view else {
                return false
            }

            let translation = panRecognizer.translation(in: hostView)
            let touchPoint = panRecognizer.location(in: hostView)
            guard abs(translation.x) > abs(translation.y),
                  starts(translation.x),
                  allowed(touchPoint) else {
                return false
            }

            let startWindowX = panRecognizer.location(in: hostView.window).x - translation.x
            if translation.x > 0, startWindowX < Self.backEdge {
                return false
            }

            var hitView = hostView.hitTest(touchPoint, with: nil)
            while let ancestorView = hitView, ancestorView !== hostView {
                if let scrollView = ancestorView as? UIScrollView,
                   scrollView.contentSize.width > scrollView.bounds.width + 1 {
                    return false
                }
                hitView = ancestorView.superview
            }

            return true
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            !(otherGestureRecognizer.view is UIScrollView)
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard otherGestureRecognizer is UIPanGestureRecognizer else {
                return false
            }
            guard let scrollView = otherGestureRecognizer.view as? UIScrollView else {
                return true
            }
            return otherGestureRecognizer !== scrollView.panGestureRecognizer
        }
    }
}

#if canImport(UIKit)
import SwiftUI
import UIKit

public struct HorizontalPan: UIGestureRecognizerRepresentable {
    public var starts: (_ translation: CGFloat) -> Bool
    public var allowed: (_ point: CGPoint) -> Bool
    public var changed: (CGFloat) -> Void
    public var ended: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    public init(
        starts: @escaping (_ translation: CGFloat) -> Bool = { _ in
            true
        },
        allowed: @escaping (_ point: CGPoint) -> Bool = { _ in
            true
        },
        changed: @escaping (CGFloat) -> Void,
        ended: @escaping (_ translation: CGFloat, _ velocity: CGFloat) -> Void
    ) {
        self.starts = starts
        self.allowed = allowed
        self.changed = changed
        self.ended = ended
    }

    public func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    public func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let panRecognizer = UIPanGestureRecognizer()
        panRecognizer.delegate = context.coordinator
        return panRecognizer
    }

    public func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.starts = starts
        context.coordinator.allowed = allowed
    }

    public func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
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

    public final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var starts: (CGFloat) -> Bool = { _ in
            true
        }
        var allowed: (CGPoint) -> Bool = { _ in
            true
        }
        private static let backEdge: CGFloat = 24

        public func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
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

        public func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            !(otherGestureRecognizer.view is UIScrollView)
        }

        public func gestureRecognizer(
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
#endif

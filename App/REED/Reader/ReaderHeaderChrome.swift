import SwiftUI
import UIKit

struct ReaderHeaderTitleView: UIViewRepresentable {
    let text: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.font = UIFont.preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.text = text
        context.coordinator.displayedText = text
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        guard context.coordinator.displayedText != text else {
            return
        }
        let previousText = context.coordinator.displayedText
        context.coordinator.displayedText = text
        if previousText != nil {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.28
            transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            label.layer.add(transition, forKey: "headerTitleFade")
        }
        label.text = text
    }

    final class Coordinator {
        var displayedText: String?
    }
}


struct ReaderHeaderChevronView: UIViewRepresentable {
    let isOpen: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIImageView {
        let imageView = UIImageView()
        let configuration = UIImage.SymbolConfiguration(textStyle: .caption2, scale: .default)
            .applying(UIImage.SymbolConfiguration(weight: .semibold))
        imageView.image = UIImage(systemName: "chevron.down", withConfiguration: configuration)
        imageView.contentMode = .center
        imageView.tintColor = UIColor { traits in
            let alpha: CGFloat = 0.72
            return traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(alpha)
                : UIColor.black.withAlphaComponent(alpha)
        }
        imageView.transform = isOpen ? CGAffineTransform(rotationAngle: .pi) : .identity
        context.coordinator.displayedOpen = isOpen
        return imageView
    }

    func updateUIView(_ imageView: UIImageView, context: Context) {
        guard context.coordinator.displayedOpen != isOpen else {
            return
        }
        let targetTransform = isOpen ? CGAffineTransform(rotationAngle: .pi) : .identity
        context.coordinator.displayedOpen = isOpen
        UIView.animate(
            withDuration: 0.34,
            delay: 0,
            usingSpringWithDamping: 0.84,
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            imageView.transform = targetTransform
        }
    }

    final class Coordinator {
        var displayedOpen: Bool?
    }
}

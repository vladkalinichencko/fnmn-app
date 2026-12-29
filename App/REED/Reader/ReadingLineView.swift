import REEDCore
import SwiftUI
import REEDDesignSystem
import UIKit

enum ReadingLineSide: String, CaseIterable, Identifiable {
    case left, right

    var id: String {
        rawValue
    }

    var name: String {
        switch self {
        case .left:
            return "Left"
        case .right:
            return "Right"
        }
    }

    var alignment: Alignment {
        switch self {
        case .left:
            return .leading
        case .right:
            return .trailing
        }
    }

    var edge: Edge.Set {
        switch self {
        case .left:
            return .leading
        case .right:
            return .trailing
        }
    }

    var opposite: Edge.Set {
        switch self {
        case .left:
            return .trailing
        case .right:
            return .leading
        }
    }
}

struct ReadingLineView: View {
    let reader: ReaderCoordinator
    var viewportMetrics: ScrollViewportMetrics?
    @State private var dragStartOffset: CGFloat?
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ReaderAppearance.lineSideKey) private var side = ReadingLineSide.left
    @AppStorage(ReaderAppearance.tapAdvanceLineKey) private var tapAdvancesLine = false

    private static let pinSize = CGSize(width: 22, height: 9)
    private static let gripSize: CGFloat = 44
    private static let edgeInset: CGFloat = 4

    private var glowColor: Color {
        REEDColor.accent.opacity(colorScheme == .dark ? 0.6 : 0.9)
    }

    private var glowRadius: CGFloat {
        colorScheme == .dark ? 3 : 5
    }

    private func displayedY(contentY: CGFloat) -> CGFloat {
        guard let metrics = viewportMetrics else {
            return contentY
        }
        let usableHeight = max(metrics.viewportHeight - metrics.topInset - metrics.bottomInset, 0)
        if tapAdvancesLine && dragStartOffset == nil && usableHeight > 0 {
            let targetY = ReaderCoordinator.scrollTargetY(
                forLineY: contentY,
                viewportHeight: usableHeight,
                viewportFraction: ReaderCoordinator.tapAdvanceViewportFraction
            )
            let clampedOffsetY = ReaderCoordinator.clampedContentOffsetY(
                forTargetY: targetY,
                contentHeight: metrics.contentHeight,
                viewportHeight: metrics.viewportHeight,
                topInset: metrics.topInset,
                bottomInset: metrics.bottomInset
            )
            if abs((clampedOffsetY + metrics.topInset) - targetY) < 0.5 {
                return usableHeight * ReaderCoordinator.tapAdvanceViewportFraction
            }
        }
        return contentY - (metrics.contentOffsetY + metrics.topInset)
    }

    var body: some View {
        if let activeLine = reader.state.line,
           let contentY = reader.y(of: activeLine) {
            let verticalOffset = displayedY(contentY: contentY)
            ZStack(alignment: side.alignment) {
                Rectangle()
                    .fill(REEDColor.accent)
                    .frame(height: 1.5)
                    .shadow(color: glowColor, radius: glowRadius)
                    .allowsHitTesting(false)

                Capsule()
                    .fill(REEDColor.accent)
                    .frame(width: Self.pinSize.width, height: Self.pinSize.height)
                    .shadow(color: glowColor, radius: glowRadius + 1)
                    .frame(width: Self.gripSize, height: Self.gripSize, alignment: side.alignment)
                    .contentShape(.rect)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .global)
                    } action: { frame in
                        reader.lineGripFrame = frame
                    }
                    .gesture(dragGesture(from: contentY))
            }
            .frame(height: Self.gripSize)
            .padding(side.edge, Self.edgeInset)
            .offset(y: verticalOffset - Self.gripSize / 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(.container, edges: side.opposite)
            .onDisappear {
                reader.lineGripFrame = nil
            }
            .sensoryFeedback(
                .impact(weight: .light, intensity: 0.5),
                trigger: reader.stop(of: activeLine)
            ) { _, _ in
                dragStartOffset != nil
            }
        }
    }

    private func dragGesture(from verticalOffset: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { dragValue in
                let initialOffset = dragStartOffset ?? verticalOffset
                dragStartOffset = initialOffset

                guard let movedLine = reader.line(near: initialOffset + dragValue.translation.height),
                      movedLine != reader.state.line else {
                    return
                }
                reader.send(.moveLine(movedLine))
            }
            .onEnded { _ in
                dragStartOffset = nil
                reader.send(.settleLine)
            }
    }
}

struct TapAdvanceInstaller: UIViewRepresentable {
    let isEnabled: Bool
    let reader: ReaderCoordinator
    let mediaPresenter: MediaPresenter?

    func makeCoordinator() -> Coordinator {
        Coordinator(reader: reader, mediaPresenter: mediaPresenter)
    }

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: InstallerView, context: Context) {
        context.coordinator.reader = reader
        context.coordinator.mediaPresenter = mediaPresenter
        context.coordinator.isEnabled = isEnabled
        uiView.coordinator = context.coordinator
        uiView.attachIfNeeded()
    }

    static func dismantleUIView(_ uiView: InstallerView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class InstallerView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            attachIfNeeded()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachIfNeeded()
        }

        func attachIfNeeded() {
            var ancestor = superview
            while let current = ancestor {
                if let scrollView = current as? UIScrollView {
                    coordinator?.attach(to: scrollView)
                    return
                }
                ancestor = current.superview
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var reader: ReaderCoordinator
        var mediaPresenter: MediaPresenter?
        var isEnabled = false {
            didSet {
                tapRecognizer.isEnabled = isEnabled
            }
        }
        private weak var attachedScrollView: UIScrollView?
        private lazy var tapRecognizer: UITapGestureRecognizer = {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            recognizer.isEnabled = isEnabled
            return recognizer
        }()

        init(reader: ReaderCoordinator, mediaPresenter: MediaPresenter?) {
            self.reader = reader
            self.mediaPresenter = mediaPresenter
        }

        func attach(to scrollView: UIScrollView) {
            guard attachedScrollView !== scrollView else {
                tapRecognizer.isEnabled = isEnabled
                return
            }
            detach()
            scrollView.addGestureRecognizer(tapRecognizer)
            attachedScrollView = scrollView
            tapRecognizer.isEnabled = isEnabled
        }

        func detach() {
            if let attachedScrollView {
                attachedScrollView.removeGestureRecognizer(tapRecognizer)
            }
            attachedScrollView = nil
        }

        @objc private func handleTap() {
            guard isEnabled,
                  reader.canAdvanceOnTap(),
                  mediaPresenter?.media == nil else {
                return
            }
            reader.send(.advanceLine)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isEnabled, reader.state.mode == .reading else {
                return false
            }
            if let gripFrame = reader.lineGripFrame,
               let window = touch.window,
               gripFrame.insetBy(dx: -8, dy: -8).contains(touch.location(in: window)) {
                return false
            }
            var currentView = touch.view
            while let view = currentView, view !== attachedScrollView {
                if view is UIControl || view is UITextField || view is UITextView {
                    return false
                }
                let typeName = String(describing: type(of: view))
                if typeName.hasPrefix("WK") || typeName.contains("AVPlayer") {
                    return false
                }
                currentView = view.superview
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let otherTap = otherGestureRecognizer as? UITapGestureRecognizer else {
                return false
            }
            return otherTap.numberOfTapsRequired == 1
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard isEnabled,
                  let otherTap = otherGestureRecognizer as? UITapGestureRecognizer else {
                return false
            }
            return otherTap.numberOfTapsRequired >= 2
        }
    }
}

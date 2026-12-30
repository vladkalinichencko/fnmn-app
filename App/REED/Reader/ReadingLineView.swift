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
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ReaderAppearance.lineSideKey) private var side = ReadingLineSide.left

    var body: some View {
        if let activeLine = reader.state.line,
           let contentY = reader.y(of: activeLine) {
            ReadingLineHost(
                reader: reader,
                contentY: contentY,
                side: side,
                isDark: colorScheme == .dark
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: side.opposite)
        }
    }
}

private struct ReadingLineHost: UIViewRepresentable {
    let reader: ReaderCoordinator
    let contentY: CGFloat
    let side: ReadingLineSide
    let isDark: Bool

    func makeUIView(context: Context) -> ReadingLineCanvasView {
        let view = ReadingLineCanvasView()
        view.configure(
            reader: reader,
            contentY: contentY,
            side: side,
            isDark: isDark
        )
        return view
    }

    func updateUIView(_ uiView: ReadingLineCanvasView, context: Context) {
        uiView.configure(
            reader: reader,
            contentY: contentY,
            side: side,
            isDark: isDark
        )
    }

    static func dismantleUIView(_ uiView: ReadingLineCanvasView, coordinator: ()) {
        uiView.detach()
    }
}

@MainActor
private final class ReadingLineCanvasView: UIView, UIGestureRecognizerDelegate {
    private static let lineHeight: CGFloat = 1.5
    private static let pinSize = CGSize(width: 22, height: 9)
    private static let edgeInset: CGFloat = 4

    private let lineLayer = CALayer()
    private let pinLayer = CALayer()
    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)
    private weak var reader: ReaderCoordinator?
    private var contentY: CGFloat = 0
    private var directLineY: CGFloat?
    private var isDirectAnimating = false
    private var side = ReadingLineSide.left
    private var isDark = false
    private var dragStartLineY: CGFloat?
    private var dragStartWindowY: CGFloat?
    private var lastFeedbackStop: Int?
    private lazy var dragRecognizer: UILongPressGestureRecognizer = {
        let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        recognizer.minimumPressDuration = 0
        recognizer.allowableMovement = .greatestFiniteMagnitude
        recognizer.cancelsTouchesInView = true
        recognizer.delegate = self
        return recognizer
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        layer.addSublayer(lineLayer)
        layer.addSublayer(pinLayer)
        addGestureRecognizer(dragRecognizer)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ReadingLineCanvasView, _) in
            view.updateColors()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            updateGripFrame()
        } else {
            reader?.lineGripFrame = nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyGeometry(at: activeLineY)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        gripRect(at: activeLineY).contains(point)
    }

    func configure(
        reader: ReaderCoordinator,
        contentY: CGFloat,
        side: ReadingLineSide,
        isDark: Bool
    ) {
        if self.reader !== reader {
            self.reader?.setDirectLineY = nil
            self.reader = reader
        }
        reader.setDirectLineY = { [weak self] nextY, animating in
            self?.setDirectLineY(nextY, isAnimating: animating)
        }
        self.contentY = contentY
        self.side = side
        self.isDark = isDark
        updateColors()
        if !isDirectAnimating {
            directLineY = nil
            applyGeometry(at: contentY)
        }
    }

    func detach() {
        reader?.setDirectLineY = nil
        reader?.lineGripFrame = nil
        reader = nil
    }

    private var activeLineY: CGFloat {
        directLineY ?? contentY
    }

    private func setDirectLineY(_ nextY: CGFloat?, isAnimating: Bool) {
        isDirectAnimating = isAnimating
        directLineY = nextY
        applyGeometry(at: nextY ?? contentY)
    }

    private func updateColors() {
        let baseAccent = UIColor(REEDColor.accent).resolvedColor(with: traitCollection)
        let glowOpacity = isDark ? REEDColor.lineGlowDarkOpacity : REEDColor.lineGlowLightOpacity
        let glowColor = baseAccent.withAlphaComponent(glowOpacity).cgColor
        let glowRadius: CGFloat = isDark ? 3 : 5

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lineLayer.backgroundColor = baseAccent.cgColor
        lineLayer.shadowColor = glowColor
        lineLayer.shadowOpacity = 1
        lineLayer.shadowRadius = glowRadius
        lineLayer.shadowOffset = .zero

        pinLayer.backgroundColor = baseAccent.cgColor
        pinLayer.cornerRadius = Self.pinSize.height / 2
        pinLayer.shadowColor = glowColor
        pinLayer.shadowOpacity = 1
        pinLayer.shadowRadius = glowRadius + 1
        pinLayer.shadowOffset = .zero
        CATransaction.commit()
    }

    private func gripRect(at lineY: CGFloat) -> CGRect {
        let size = REEDMetrics.touchTarget
        let originX: CGFloat = switch side {
        case .left:
            Self.edgeInset
        case .right:
            bounds.width - Self.edgeInset - size
        }
        return CGRect(
            x: originX,
            y: lineY - size / 2,
            width: size,
            height: size
        )
    }

    private func applyGeometry(at lineY: CGFloat) {
        guard bounds.width > 0 else {
            return
        }
        let lineX: CGFloat = switch side {
        case .left:
            Self.edgeInset
        case .right:
            0
        }
        let lineWidth = max(0, bounds.width - Self.edgeInset)
        let pinX: CGFloat = switch side {
        case .left:
            Self.edgeInset
        case .right:
            bounds.width - Self.edgeInset - Self.pinSize.width
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lineLayer.frame = CGRect(
            x: lineX,
            y: lineY - Self.lineHeight / 2,
            width: lineWidth,
            height: Self.lineHeight
        )
        pinLayer.frame = CGRect(
            x: pinX,
            y: lineY - Self.pinSize.height / 2,
            width: Self.pinSize.width,
            height: Self.pinSize.height
        )
        CATransaction.commit()
        updateGripFrame()
    }

    private func updateGripFrame() {
        guard let window, bounds.width > 0 else {
            return
        }
        reader?.lineGripFrame = convert(gripRect(at: activeLineY), to: window)
    }

    @objc private func handleDrag(_ recognizer: UILongPressGestureRecognizer) {
        guard let reader, let window else {
            return
        }
        let windowY = recognizer.location(in: window).y
        switch recognizer.state {
        case .began:
            dragStartLineY = activeLineY
            dragStartWindowY = windowY
            lastFeedbackStop = reader.state.line.flatMap { reader.stop(of: $0) }
            impactGenerator.prepare()
        case .changed:
            guard let dragStartLineY, let dragStartWindowY else {
                return
            }
            let targetY = dragStartLineY + (windowY - dragStartWindowY)
            guard let movedLine = reader.line(near: targetY),
                  movedLine != reader.state.line else {
                return
            }
            let nextStop = reader.stop(of: movedLine)
            if nextStop != lastFeedbackStop {
                lastFeedbackStop = nextStop
                impactGenerator.impactOccurred(intensity: 0.5)
            }
            reader.send(.moveLine(movedLine))
        case .ended, .cancelled, .failed:
            dragStartLineY = nil
            dragStartWindowY = nil
            lastFeedbackStop = nil
            reader.send(.settleLine)
        default:
            break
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

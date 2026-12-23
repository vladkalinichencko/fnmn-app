import REEDCore
import SwiftUI
import REEDDesignSystem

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
    @State private var dragStartOffset: CGFloat?
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ReaderAppearance.lineSideKey) private var side = ReadingLineSide.left
    @AppStorage(ReaderAppearance.lineAutoScrollKey) private var autoScrollsLine = false

    private static let pinSize = CGSize(width: 22, height: 9)
    private static let gripSize: CGFloat = 44
    private static let edgeInset: CGFloat = 4

    private var glowColor: Color {
        REEDColor.accent.opacity(colorScheme == .dark ? 0.6 : 0.9)
    }

    private var glowRadius: CGFloat {
        colorScheme == .dark ? 3 : 5
    }

    var body: some View {
        if let activeLine = reader.state.line,
           let verticalOffset = reader.y(of: activeLine) {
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
                    .gesture(dragGesture(from: verticalOffset))
            }
            .frame(height: Self.gripSize)
            .padding(side.edge, Self.edgeInset)
            .offset(y: verticalOffset - Self.gripSize / 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(.container, edges: side.opposite)
            .sensoryFeedback(
                .impact(weight: .light, intensity: 0.5),
                trigger: reader.stop(of: activeLine)
            ) { _, _ in
                dragStartOffset != nil
            }
        }
    }

    private func dragGesture(from verticalOffset: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(ReadingSession.column))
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
                reader.send(.settleLine(scrollToTop: autoScrollsLine))
            }
    }
}

import SwiftUI

public struct TurnedRectangle: Shape {
    public let cornerRadius: CGFloat
    public var degrees: Double
    public var scale: CGFloat
    public var offset: CGSize

    public init(
        cornerRadius: CGFloat,
        degrees: Double = 0,
        scale: CGFloat = 1,
        offset: CGSize = .zero
    ) {
        self.cornerRadius = cornerRadius
        self.degrees = degrees
        self.scale = scale
        self.offset = offset
    }

    public func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: cornerRadius)
            .path(in: rect)
            .applying(
                CGAffineTransform(translationX: rect.midX + offset.width, y: rect.midY + offset.height)
                    .rotated(by: degrees * .pi / 180)
                    .scaledBy(x: scale, y: scale)
                    .translatedBy(x: -rect.midX, y: -rect.midY)
            )
    }
}

public extension EnvironmentValues {
    @Entry var plateTint: Color = REEDColor.plateTint
}

public extension View {
    func reedPlate(cornerRadius: CGFloat = REEDRadius.plate) -> some View {
        reedPlate(in: RoundedRectangle(cornerRadius: cornerRadius))
    }

    func reedPlate(in shape: some Shape) -> some View {
        modifier(REEDPlateModifier(shape: shape))
    }
}

private struct REEDPlateModifier<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.plateTint) private var tint

    func body(content: Content) -> some View {
        if #available(macOS 26, iOS 26, *) {
            content
                .background {
                    shape.fill(tint.opacity(0.7))
                }
                .glassEffect(.regular.tint(tint.opacity(0.85)), in: shape)
        } else {
            content
                .background {
                    shape.fill(tint)
                }
        }
    }
}

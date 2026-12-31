import CoreGraphics
import SwiftUI

public enum REEDSurfaceRole: Equatable, Sendable {
    case plate(cornerRadius: CGFloat = REEDRadius.plate)
    case subtle(cornerRadius: CGFloat = REEDRadius.serverCard)
    case floatingBar(cornerRadius: CGFloat = REEDRadius.floatingBar)
    case floatingCapsule
}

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
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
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

public struct REEDGlassGroup<Content: View>: View {
    public let spacing: CGFloat
    private let content: Content

    public init(
        spacing: CGFloat = REEDMetrics.listRowSpacing,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        GlassEffectContainer(spacing: spacing) {
            HStack(spacing: spacing) {
                content
            }
        }
    }
}

public extension View {
    func reedSurface(_ role: REEDSurfaceRole) -> some View {
        modifier(REEDSurfaceModifier(role: role))
    }

    func reedPlate(in shape: some Shape) -> some View {
        modifier(REEDPlateShapeModifier(shape: shape))
    }

    func reedHoverRow(cornerRadius: CGFloat = REEDRadius.row) -> some View {
        modifier(REEDHoverRowModifier(cornerRadius: cornerRadius))
    }
}

private struct REEDSurfaceModifier: ViewModifier {
    let role: REEDSurfaceRole

    @ViewBuilder
    func body(content: Content) -> some View {
        switch role {
        case let .plate(cornerRadius):
            content
                .reedPlate(in: RoundedRectangle(cornerRadius: cornerRadius))
        case let .subtle(cornerRadius):
            content
                .background {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(REEDColor.subtleCardFill)
                }
        case let .floatingBar(cornerRadius):
            content
                .padding(.horizontal, REEDSpacing.gap)
                .padding(.vertical, REEDSpacing.md)
                .background {
                    Color.clear
                        .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                }
                .padding(.horizontal, REEDSpacing.gutter)
                .padding(.vertical, REEDSpacing.sm)
        case .floatingCapsule:
            content
                .padding(.horizontal, REEDSpacing.md)
                .padding(.vertical, REEDSpacing.md)
                .frame(minHeight: REEDMetrics.touchTarget)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: REEDRadius.toast, style: .continuous))
                .padding(.horizontal, REEDSpacing.gutter)
                .padding(.vertical, REEDMetrics.listRowSpacing)
        }
    }
}

private struct REEDPlateShapeModifier<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.plateTint) private var tint

    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(tint.opacity(0.7))
            }
            .glassEffect(.regular.tint(tint.opacity(0.85)), in: shape)
    }
}

private struct REEDHoverRowModifier: ViewModifier {
    let cornerRadius: CGFloat
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(isHovered ? REEDColor.hoverFill : Color.clear)
            }
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

import SwiftUI

enum ServerTheme {
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
    }

    enum Radius {
        static let inner: CGFloat = 12
        static let row: CGFloat = 16
        static let card: CGFloat = 20
    }

    enum Metrics {
        static let popoverWidth: CGFloat = 376
        static let jobsMaxHeight: CGFloat = 216
        static let statusDotSize: CGFloat = 8
        static let iconButtonSize: CGFloat = 28
    }

    static let accent = Color.red
    static let surfaceBackground = Color(nsColor: .controlBackgroundColor).opacity(0.55)
    static let border = Color.primary.opacity(0.08)
}

extension View {
    @ViewBuilder
    func serverGlassCard(cornerRadius: CGFloat = ServerTheme.Radius.card) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(shape.fill(.ultraThinMaterial))
                .overlay(shape.stroke(ServerTheme.border, lineWidth: 0.5))
        }
    }

    @ViewBuilder
    func serverGlassCapsule(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                glassEffect(.regular.tint(ServerTheme.accent).interactive(), in: .capsule)
            } else {
                glassEffect(.regular.interactive(), in: .capsule)
            }
        } else {
            if prominent {
                background(Capsule().fill(ServerTheme.accent))
            } else {
                background(Capsule().fill(.ultraThinMaterial))
                    .overlay(Capsule().stroke(ServerTheme.border, lineWidth: 0.5))
            }
        }
    }

    @ViewBuilder
    func serverGlassCircle(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                glassEffect(.regular.tint(ServerTheme.accent).interactive(), in: .circle)
            } else {
                glassEffect(.regular.interactive(), in: .circle)
            }
        } else {
            if prominent {
                background(Circle().fill(ServerTheme.accent))
            } else {
                background(Circle().fill(.ultraThinMaterial))
                    .overlay(Circle().stroke(ServerTheme.border, lineWidth: 0.5))
            }
        }
    }
}

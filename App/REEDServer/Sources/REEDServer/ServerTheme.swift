import REEDCore
import SwiftUI

enum ServerTheme {
    enum Spacing {
        static let xs: CGFloat = REEDDesign.Spacing.xs
        static let sm: CGFloat = REEDDesign.Spacing.sm
        static let md: CGFloat = REEDDesign.Spacing.md
        static let outer: CGFloat = REEDDesign.Spacing.gap
    }

    enum Radius {
        static let row: CGFloat = REEDDesign.Radius.control
        static let card: CGFloat = REEDDesign.Radius.concentric(
            REEDDesign.Radius.plate,
            inset: REEDDesign.Spacing.gutter
        )
        static let qr: CGFloat = REEDDesign.Radius.concentric(
            card,
            inset: REEDDesign.Spacing.xs
        )
    }

    enum Metrics {
        static let popoverWidth: CGFloat = 320
        static let jobsMaxHeight: CGFloat = 240
        static let iconColumnWidth: CGFloat = 20
        static let headerButtonSize: CGFloat = 28
        static let qrSize: CGFloat = 96
    }

    static let accent = REEDDesign.accent
    static let metaText = REEDDesign.metaText
}

struct ServerGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                HStack(spacing: spacing) {
                    content()
                }
            }
        } else {
            HStack(spacing: spacing) {
                content()
            }
        }
    }
}

struct ServerHeaderIconButton: View {
    let systemImage: String
    let helpText: String
    var prominent = false
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        if #available(macOS 26, *) {
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(
                        width: ServerTheme.Metrics.headerButtonSize,
                        height: ServerTheme.Metrics.headerButtonSize
                    )
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background {
                if prominent {
                    Circle()
                        .fill(ServerTheme.accent)
                }
            }
            .glassEffect(
                prominent
                    ? .regular.tint(ServerTheme.accent).interactive()
                    : .regular.interactive(),
                in: .circle
            )
            .opacity(isDisabled ? 0.35 : 1)
            .disabled(isDisabled)
            .help(helpText)
        } else {
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(
                        width: ServerTheme.Metrics.headerButtonSize,
                        height: ServerTheme.Metrics.headerButtonSize
                    )
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isDisabled)
            .help(helpText)
        }
    }
}

struct ServerHeaderSpinner: View {
    var body: some View {
        if #available(macOS 26, *) {
            ProgressView()
                .controlSize(.mini)
                .frame(
                    width: ServerTheme.Metrics.headerButtonSize,
                    height: ServerTheme.Metrics.headerButtonSize
                )
                .glassEffect(.regular, in: .circle)
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(
                    width: ServerTheme.Metrics.headerButtonSize,
                    height: ServerTheme.Metrics.headerButtonSize
                )
        }
    }
}

extension View {
    @ViewBuilder
    func serverSystemButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                self
                    .buttonStyle(.glassProminent)
                    .tint(ServerTheme.accent)
            } else {
                self
                    .buttonStyle(.glass)
            }
        } else {
            if prominent {
                self
                    .buttonStyle(.borderedProminent)
                    .tint(ServerTheme.accent)
            } else {
                self
                    .buttonStyle(.bordered)
            }
        }
    }

    func serverSubtleCard(cornerRadius: CGFloat = ServerTheme.Radius.card) -> some View {
        self
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.primary.opacity(0.045))
            }
    }

    func serverHoverRow(cornerRadius: CGFloat = ServerTheme.Radius.row) -> some View {
        modifier(ServerHoverRowModifier(cornerRadius: cornerRadius))
    }
}

private struct ServerHoverRowModifier: ViewModifier {
    let cornerRadius: CGFloat
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.06) : Color.clear)
            }
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

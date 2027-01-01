import SwiftUI

public enum REEDIconButtonSize: Sendable {
    case compact
    case control
    case regular
    case prominent

    public var points: CGFloat {
        switch self {
        case .compact:
            REEDMetrics.headerButtonSize
        case .control:
            32
        case .regular:
            36
        case .prominent:
            40
        }
    }

    public var iconFont: Font {
        switch self {
        case .compact:
            .system(size: 12, weight: .semibold)
        case .control:
            .subheadline.weight(.semibold)
        case .regular:
            .body
        case .prominent:
            .title3
        }
    }
}

public enum REEDIconButtonVariant: Sendable {
    case glass
    case glassProminent
    case solidAccent
    case plain
    case plainSecondary
}

public struct REEDIconButton: View {
    public let title: String
    public let systemImage: String
    public var size: REEDIconButtonSize
    public var variant: REEDIconButtonVariant
    public var isDisabled: Bool
    public var isBusy: Bool
    public var tooltip: String?
    public let action: () -> Void

    public init(
        _ title: String,
        systemImage: String,
        size: REEDIconButtonSize = .compact,
        variant: REEDIconButtonVariant = .glass,
        isDisabled: Bool = false,
        isBusy: Bool = false,
        tooltip: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.size = size
        self.variant = variant
        self.isDisabled = isDisabled
        self.isBusy = isBusy
        self.tooltip = tooltip
        self.action = action
    }

    public var body: some View {
        let base = Button(action: action) {
            if isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .tint(busyTint)
            } else {
                Image(systemName: systemImage)
                    .font(size.iconFont)
            }
        }
        .accessibilityLabel(tooltip ?? title)
        .frame(width: size.points, height: size.points)
        .contentShape(.circle)
        .buttonStyle(.plain)

        styled(base)
            .opacity(isDisabled && !isBusy ? 0.35 : 1)
            .disabled(isDisabled || isBusy)
            .help(tooltip ?? title)
    }

    private var busyTint: Color {
        switch variant {
        case .glassProminent, .solidAccent:
            return REEDColor.onAccent
        case .glass, .plain:
            return .primary
        case .plainSecondary:
            return .secondary
        }
    }

    @ViewBuilder
    private func styled<V: View>(_ view: V) -> some View {
        switch variant {
        case .glass:
            view
                .foregroundStyle(.primary)
                .glassEffect(.regular.interactive(), in: .circle)
        case .glassProminent:
            view
                .foregroundStyle(REEDColor.onAccent)
                .background {
                    Circle()
                        .fill(REEDColor.accent)
                }
                .glassEffect(.regular.tint(REEDColor.accent).interactive(), in: .circle)
        case .solidAccent:
            view
                .foregroundStyle(REEDColor.onAccent)
                .background(REEDColor.accent, in: .circle)
        case .plain:
            view
                .foregroundStyle(.primary)
        case .plainSecondary:
            view
                .foregroundStyle(.secondary)
        }
    }
}

public struct REEDCopyIconButton: View {
    public let title: String
    public var systemImage: String
    public var size: REEDIconButtonSize
    public var variant: REEDIconButtonVariant
    public var isDisabled: Bool
    public let action: () -> Void

    @State private var didCopy = false
    @State private var copyTick = 0

    public init(
        _ title: String,
        systemImage: String = "doc.on.doc",
        size: REEDIconButtonSize = .compact,
        variant: REEDIconButtonVariant = .plain,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.size = size
        self.variant = variant
        self.isDisabled = isDisabled
        self.action = action
    }

    public var body: some View {
        REEDIconButton(
            didCopy ? "Copied" : title,
            systemImage: didCopy ? "checkmark" : systemImage,
            size: size,
            variant: variant,
            isDisabled: isDisabled
        ) {
            action()
            withAnimation(REEDMotion.snappy) {
                didCopy = true
            }
            copyTick &+= 1
        }
        .task(id: copyTick) {
            guard didCopy else {
                return
            }
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else {
                return
            }
            withAnimation(REEDMotion.snappy) {
                didCopy = false
            }
        }
        .contentTransition(.symbolEffect(.replace))
        .accessibilityLabel(didCopy ? "Copied" : title)
    }
}

public struct REEDGlassSpinner: View {
    public var size: REEDIconButtonSize

    public init(size: REEDIconButtonSize = .compact) {
        self.size = size
    }

    public var body: some View {
        ProgressView()
            .controlSize(.mini)
            .frame(width: size.points, height: size.points)
            .glassEffect(.regular, in: .circle)
    }
}

public struct REEDGraySpinner: ProgressViewStyle {
    public init() {
    }

    public func makeBody(configuration: Configuration) -> some View {
        ProgressView(configuration)
            .tint(.secondary)
    }
}

public struct REEDLoadingView: View {
    public init() {
    }

    public var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

public struct REEDDisclosureChevron: View {
    public let open: Bool
    public var width: CGFloat

    public init(open: Bool, width: CGFloat = 18) {
        self.open = open
        self.width = width
    }

    public var body: some View {
        Image(systemName: "chevron.right")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: width, height: width)
            .accessibilityHidden(true)
    }
}

public extension View {
    @ViewBuilder
    func reedSystemButton(prominent: Bool = false) -> some View {
        if prominent {
            font(.system(.body, design: .default))
                .buttonStyle(.glassProminent)
                .tint(REEDColor.accent)
                .foregroundStyle(REEDColor.onAccent)
        } else {
            font(.system(.body, design: .default))
                .buttonStyle(.glass)
        }
    }
}

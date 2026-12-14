import SwiftUI

public struct REEDIconButton: View {
    public let title: String
    public let systemImage: String
    public var prominent: Bool
    public var isDisabled: Bool
    public var size: CGFloat
    public let action: () -> Void

    public init(
        _ title: String,
        systemImage: String,
        prominent: Bool = false,
        isDisabled: Bool = false,
        size: CGFloat = REEDMetrics.headerButtonSize,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.prominent = prominent
        self.isDisabled = isDisabled
        self.size = size
        self.action = action
    }

    public var body: some View {
        if #available(macOS 26, iOS 26, *) {
            Button(title, systemImage: systemImage, action: action)
                .labelStyle(.iconOnly)
                .font(.system(size: max(size * 0.43, 12), weight: .semibold))
                .frame(width: size, height: size)
                .contentShape(.circle)
                .buttonStyle(.plain)
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .background {
                    if prominent {
                        Circle()
                            .fill(REEDColor.accent)
                    }
                }
                .glassEffect(
                    prominent
                        ? .regular.tint(REEDColor.accent).interactive()
                        : .regular.interactive(),
                    in: .circle
                )
                .opacity(isDisabled ? 0.35 : 1)
                .disabled(isDisabled)
                .help(title)
        } else {
            Button(title, systemImage: systemImage, action: action)
                .labelStyle(.iconOnly)
                .font(.system(size: max(size * 0.43, 12), weight: .semibold))
                .frame(width: size, height: size)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isDisabled)
                .help(title)
        }
    }
}

public struct REEDGlassSpinner: View {
    public var size: CGFloat

    public init(size: CGFloat = REEDMetrics.headerButtonSize) {
        self.size = size
    }

    public var body: some View {
        if #available(macOS 26, iOS 26, *) {
            ProgressView()
                .controlSize(.mini)
                .frame(width: size, height: size)
                .glassEffect(.regular, in: .circle)
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(width: size, height: size)
        }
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

import SwiftUI

public enum REEDNoticeTone: Equatable, Sendable {
    case info
    case error
}

public struct REEDNoticeBanner: View {
    public let message: String
    public let tone: REEDNoticeTone
    public var actionTitle: String?
    public var onAction: (() -> Void)?
    public var onDismiss: (() -> Void)?

    public init(
        message: String,
        tone: REEDNoticeTone = .info,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.message = message
        self.tone = tone
        self.actionTitle = actionTitle
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(spacing: REEDSpacing.sm) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(tone == .error ? REEDColor.accent : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: REEDSpacing.xs)
            if let actionTitle, let onAction {
                Button(actionTitle, action: onAction)
                    .reedSystemButton()
                    .controlSize(.small)
            }
            if let onDismiss {
                Button("Dismiss", systemImage: "xmark", action: onDismiss)
                    .labelStyle(.iconOnly)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .help("Dismiss")
            }
        }
        .padding(.horizontal, REEDSpacing.md)
        .padding(.vertical, REEDSpacing.sm)
        .reedSurface(.subtle(cornerRadius: REEDRadius.row))
    }
}

import SwiftUI

public enum REEDJobTone: Equatable, Sendable {
    case active
    case neutral
    case failed

    public var color: Color {
        switch self {
        case .active, .failed:
            REEDColor.accent
        case .neutral:
            .secondary
        }
    }
}

public enum REEDJobProgress: Equatable, Sendable {
    case none
    case indeterminate
    case determinate(done: Int, total: Int)
}

public struct REEDJobRow<ExpandedContent: View>: View {
    public let title: String
    public let symbolName: String
    public let statusText: String
    public let tone: REEDJobTone
    public let progress: REEDJobProgress
    public let isExpanded: Bool
    public let onToggleExpand: () -> Void
    private let expandedContent: ExpandedContent

    public init(
        title: String,
        symbolName: String,
        statusText: String,
        tone: REEDJobTone,
        progress: REEDJobProgress = .none,
        isExpanded: Bool = false,
        onToggleExpand: @escaping () -> Void,
        @ViewBuilder expandedContent: () -> ExpandedContent
    ) {
        self.title = title
        self.symbolName = symbolName
        self.statusText = statusText
        self.tone = tone
        self.progress = progress
        self.isExpanded = isExpanded
        self.onToggleExpand = onToggleExpand
        self.expandedContent = expandedContent()
    }

    private var contentLeadingInset: CGFloat {
        REEDMetrics.iconColumnWidth + REEDSpacing.sm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: REEDMetrics.listRowSpacing) {
            Button(action: onToggleExpand) {
                HStack(alignment: .center, spacing: REEDSpacing.sm) {
                    Image(systemName: symbolName)
                        .font(.body)
                        .foregroundStyle(tone.color)
                        .frame(width: REEDMetrics.iconColumnWidth, alignment: .center)

                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: REEDSpacing.sm)

                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(tone.color)
                        .monospacedDigit()
                        .fixedSize()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            switch progress {
            case .none:
                EmptyView()
            case .indeterminate:
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(REEDColor.accent)
                    .padding(.leading, contentLeadingInset)
            case let .determinate(done, total):
                ProgressView(
                    value: Double(min(done, total)),
                    total: Double(max(total, 1))
                )
                .progressViewStyle(.linear)
                .tint(REEDColor.accent)
                .padding(.leading, contentLeadingInset)
            }

            if isExpanded {
                expandedContent
                    .padding(.leading, contentLeadingInset)
            }
        }
        .padding(.horizontal, REEDSpacing.sm)
        .padding(.vertical, REEDSpacing.sm)
        .background {
            if isExpanded {
                RoundedRectangle(cornerRadius: REEDRadius.row)
                    .fill(REEDColor.expandedFill)
            }
        }
        .reedHoverRow()
    }
}

public extension REEDJobRow where ExpandedContent == EmptyView {
    init(
        title: String,
        symbolName: String,
        statusText: String,
        tone: REEDJobTone,
        progress: REEDJobProgress = .none,
        onToggleExpand: @escaping () -> Void = {}
    ) {
        self.init(
            title: title,
            symbolName: symbolName,
            statusText: statusText,
            tone: tone,
            progress: progress,
            isExpanded: false,
            onToggleExpand: onToggleExpand,
            expandedContent: {
                EmptyView()
            }
        )
    }
}

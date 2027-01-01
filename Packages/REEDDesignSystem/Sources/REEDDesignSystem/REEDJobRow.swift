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
    @Binding public var isExpanded: Bool
    private let expandedContent: ExpandedContent

    public init(
        title: String,
        symbolName: String,
        statusText: String,
        tone: REEDJobTone,
        progress: REEDJobProgress = .none,
        isExpanded: Binding<Bool> = .constant(false),
        @ViewBuilder expandedContent: () -> ExpandedContent
    ) {
        self.title = title
        self.symbolName = symbolName
        self.statusText = statusText
        self.tone = tone
        self.progress = progress
        self._isExpanded = isExpanded
        self.expandedContent = expandedContent()
    }

    private var contentLeadingInset: CGFloat {
        REEDMetrics.iconColumnWidth + REEDSpacing.sm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: REEDMetrics.listRowSpacing) {
            Button {
                isExpanded.toggle()
            } label: {
                REEDRow(alignment: .center, spacing: REEDSpacing.sm, horizontalPadding: 0, verticalPadding: 0) {
                    Image(systemName: symbolName)
                        .font(.body)
                        .foregroundStyle(tone.color)
                        .frame(width: REEDMetrics.iconColumnWidth, alignment: .center)
                } content: {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } trailing: {
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(tone.color)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            .buttonStyle(.plain)

            switch progress {
            case .none:
                EmptyView()
            case .indeterminate:
                REEDProgressLine(progress: nil)
                    .padding(.leading, contentLeadingInset)
            case let .determinate(done, total):
                let fraction = Double(min(done, total)) / Double(max(total, 1))
                REEDProgressLine(progress: fraction)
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
        progress: REEDJobProgress = .none
    ) {
        self.init(
            title: title,
            symbolName: symbolName,
            statusText: statusText,
            tone: tone,
            progress: progress,
            isExpanded: .constant(false),
            expandedContent: {
                EmptyView()
            }
        )
    }
}

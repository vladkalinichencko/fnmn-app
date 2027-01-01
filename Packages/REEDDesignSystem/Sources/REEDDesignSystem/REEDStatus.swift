import SwiftUI

public enum REEDStatusTone: Sendable {
    case ok
    case attention
    case muted

    public var color: Color {
        switch self {
        case .ok:
            return .primary
        case .attention:
            return REEDColor.destructive
        case .muted:
            return REEDColor.metaText
        }
    }
}

public struct REEDStatusRow: View {
    public let title: String
    public let value: String
    public let symbolName: String
    public var tone: REEDStatusTone
    public var isSpinning: Bool
    public var trailingSymbolName: String?

    public init(
        title: String,
        value: String,
        symbolName: String,
        tone: REEDStatusTone = .ok,
        isSpinning: Bool = false,
        trailingSymbolName: String? = nil
    ) {
        self.title = title
        self.value = value
        self.symbolName = symbolName
        self.tone = tone
        self.isSpinning = isSpinning
        self.trailingSymbolName = trailingSymbolName
    }

    public var body: some View {
        HStack(alignment: .center, spacing: REEDSpacing.sm) {
            Image(systemName: symbolName)
                .frame(width: REEDMetrics.iconColumnWidth, alignment: .center)

            Text(title)
                .lineLimit(1)

            Spacer(minLength: REEDSpacing.xs)

            HStack(alignment: .center, spacing: REEDSpacing.xs) {
                if isSpinning {
                    ProgressView()
                        .controlSize(.mini)
                }

                Text(value)
                    .lineLimit(1)

                if let trailingSymbolName {
                    Image(systemName: trailingSymbolName)
                }
            }
        }
        .font(.body.weight(.medium))
        .foregroundStyle(tone.color)
        .padding(.vertical, REEDSpacing.xxs)
    }
}

public struct REEDStatusLine: View {
    public let text: String
    public var symbolName: String?
    public var isSpinning: Bool
    public var tone: REEDJobTone
    public var lineLimit: Int

    public init(
        text: String,
        symbolName: String? = nil,
        isSpinning: Bool = false,
        tone: REEDJobTone = .neutral,
        lineLimit: Int = 2
    ) {
        self.text = text
        self.symbolName = symbolName
        self.isSpinning = isSpinning
        self.tone = tone
        self.lineLimit = lineLimit
    }

    public var body: some View {
        HStack(alignment: .center, spacing: REEDSpacing.xs) {
            if isSpinning {
                ProgressView()
                    .controlSize(.mini)
                    .progressViewStyle(REEDGraySpinner())
                    .frame(width: 16, height: 16)
            } else if let symbolName {
                Image(systemName: symbolName)
                    .frame(width: 16, height: 16)
            }
            Text(text)
                .lineLimit(lineLimit)
                .multilineTextAlignment(.leading)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(REEDColor.metaText)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

public struct REEDCountTitle: View {
    public let title: AttributedString
    public let count: Int?
    public var font: Font
    public var lineLimit: Int

    public init(
        _ title: String,
        count: Int?,
        font: Font = REEDTypography.groupTitle,
        lineLimit: Int = 2
    ) {
        self.title = AttributedString(title)
        self.count = count
        self.font = font
        self.lineLimit = lineLimit
    }

    public init(
        _ title: AttributedString,
        count: Int?,
        font: Font = REEDTypography.groupTitle,
        lineLimit: Int = 2
    ) {
        self.title = title
        self.count = count
        self.font = font
        self.lineLimit = lineLimit
    }

    private var combinedTitle: AttributedString {
        var result = title
        if let count, count > 0 {
            var suffix = AttributedString("\u{00A0}\u{00A0}\(count.formatted(.number))")
            suffix.foregroundColor = REEDColor.metaText
            suffix.font = font.monospacedDigit()
            result.append(suffix)
        }
        return result
    }

    public var body: some View {
        Text(combinedTitle)
            .font(font)
            .foregroundStyle(.primary)
            .lineLimit(lineLimit)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

public struct REEDWidgetSectionHeader: View {
    public let title: String

    public init(title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
            .font(REEDTypography.widgetHeader)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

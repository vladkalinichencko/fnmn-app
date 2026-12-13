import SwiftUI
import WidgetKit

enum WidgetLayout {
    static let spacing: CGFloat = 4
    static let gap: CGFloat = 8
    static let headerHeight: CGFloat = 16
    static let coverRadius: CGFloat = 10

    struct ContinuePlan: Equatable {
        var featured: Bool
        var rows: Int
        var columns: Int
        var itemCount: Int
    }

    static func continuePlan(for family: WidgetFamily) -> ContinuePlan {
        switch family {
        case .systemSmall:
            return ContinuePlan(featured: false, rows: 1, columns: 1, itemCount: 1)
        case .systemMedium:
            return ContinuePlan(featured: false, rows: 2, columns: 1, itemCount: 2)
        case .systemLarge:
            return ContinuePlan(featured: true, rows: 2, columns: 1, itemCount: 3)
        case .systemExtraLarge:
            return ContinuePlan(featured: true, rows: 4, columns: 2, itemCount: 7)
        case .systemExtraLargePortrait:
            return ContinuePlan(featured: true, rows: 5, columns: 1, itemCount: 6)
        default:
            return ContinuePlan(featured: false, rows: 1, columns: 1, itemCount: 1)
        }
    }
}

struct ProgressLine: View {
    let progress: Double?
    var color: Color = .red

    static let inset: CGFloat = 8
    static let thickness: CGFloat = 3
    static let rowMaxWidth: CGFloat = 140
    static var clearance: CGFloat {
        inset + thickness + 5
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if let progress, progress > 0 {
                    Capsule()
                        .fill(color)
                        .frame(width: max(geometry.size.width * min(progress, 1), Self.thickness))
                }
            }
        }
        .frame(height: Self.thickness)
    }
}

extension View {
    func progressLine(_ progress: Double?, cornerRadius: CGFloat, color: Color = .red) -> some View {
        overlay(alignment: .bottom) {
            if let progress, progress > 0 {
                ProgressLine(progress: progress, color: color)
                    .padding(.horizontal, cornerRadius)
                    .padding(.bottom, ProgressLine.inset)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct WidgetSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}



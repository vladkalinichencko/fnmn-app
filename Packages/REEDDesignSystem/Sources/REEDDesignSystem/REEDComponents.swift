import CoreGraphics
import CoreImage
import Foundation
import SwiftUI

public struct REEDSegmentedProgressLine: View {
    public let segments: [(weight: Double, fill: Double)]
    public var color: Color
    public var spacing: CGFloat

    public init(
        segments: [(weight: Double, fill: Double)],
        color: Color = REEDColor.accent,
        spacing: CGFloat = 3
    ) {
        self.segments = segments
        self.color = color
        self.spacing = spacing
    }

    public var body: some View {
        let normalized = segments.map { segment in
            (
                weight: max(segment.weight, 0.001),
                fill: min(max(segment.fill, 0), 1)
            )
        }
        SegmentedProgressLayout(
            segments: normalized,
            spacing: spacing,
            thickness: REEDMetrics.progressThickness
        ) {
            ForEach(normalized.indices, id: \.self) { index in
                Capsule()
                    .fill(.quaternary)
                if normalized[index].fill > 0 {
                    Capsule()
                        .fill(color)
                }
            }
        }
        .frame(height: REEDMetrics.progressThickness)
    }
}

private struct SegmentedProgressLayout: Layout {
    let segments: [(weight: Double, fill: Double)]
    let spacing: CGFloat
    let thickness: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? thickness)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard !segments.isEmpty else {
            return
        }
        let totalSpacing = spacing * CGFloat(max(segments.count - 1, 0))
        let availableWidth = max(bounds.width - totalSpacing, 0)
        let totalWeight = segments.reduce(0) { $0 + $1.weight }
        var cursorX = bounds.minX
        var viewIndex = 0
        for segment in segments {
            guard viewIndex < subviews.count else {
                break
            }
            let ratio = totalWeight > 0 ? CGFloat(segment.weight / totalWeight) : 0
            let trackWidth = availableWidth * ratio
            subviews[viewIndex].place(
                at: CGPoint(x: cursorX, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: trackWidth, height: bounds.height)
            )
            viewIndex += 1
            if segment.fill > 0, viewIndex < subviews.count {
                let fillWidth = max(trackWidth * CGFloat(segment.fill), min(thickness, trackWidth))
                subviews[viewIndex].place(
                    at: CGPoint(x: cursorX, y: bounds.minY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: fillWidth, height: bounds.height)
                )
                viewIndex += 1
            }
            cursorX += trackWidth + spacing
        }
    }
}

public struct REEDProgressLine: View {
    public let progress: Double?
    public var color: Color

    public static let inset: CGFloat = REEDMetrics.progressInset
    public static let thickness: CGFloat = REEDMetrics.progressThickness
    public static let rowMaxWidth: CGFloat = REEDMetrics.progressRowMaxWidth

    public static var clearance: CGFloat {
        REEDMetrics.progressClearance
    }

    public init(progress: Double?, color: Color = REEDColor.accent) {
        self.progress = progress
        self.color = color
    }

    public var body: some View {
        let clampedProgress = min(max(progress ?? 0, 0), 1)
        ProgressFillLayout(progress: clampedProgress, minWidth: REEDMetrics.progressThickness) {
            Capsule()
                .fill(.quaternary)
            if clampedProgress > 0 {
                Capsule()
                    .fill(color)
            }
        }
        .frame(height: REEDMetrics.progressThickness)
    }
}

private struct ProgressFillLayout: Layout {
    let progress: Double
    let minWidth: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? minWidth)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let background = subviews.first else {
            return
        }
        background.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(bounds.size)
        )
        guard subviews.count > 1 else {
            return
        }
        let fillWidth = min(max(bounds.width * progress, minWidth), bounds.width)
        subviews[1].place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: fillWidth, height: bounds.height)
        )
    }
}

public extension View {
    func reedProgressLine(
        _ progress: Double?,
        cornerRadius: CGFloat,
        color: Color = REEDColor.accent,
        showsEmpty: Bool = false
    ) -> some View {
        overlay(alignment: .bottom) {
            if showsEmpty || (progress ?? 0) > 0 {
                REEDProgressLine(progress: progress, color: color)
                    .padding(.horizontal, cornerRadius)
                    .padding(.bottom, REEDMetrics.progressInset)
                    .allowsHitTesting(false)
            }
        }
    }
}

public struct REEDProgressRing: View {
    public let fraction: Double?
    public var lineWidth: CGFloat

    public init(fraction: Double?, lineWidth: CGFloat = 3) {
        self.fraction = fraction
        self.lineWidth = lineWidth
    }

    public var body: some View {
        ZStack {
            Circle()
                .stroke(.secondary.opacity(0.3), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(fraction ?? 0, 0), 1))
                .stroke(.tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(lineWidth / 2)
    }
}

public struct REEDCornerBadge: View {
    public let systemImage: String
    public var foregroundStyle: Color
    public var showsBacking: Bool

    public init(
        systemImage: String,
        foregroundStyle: Color = REEDColor.accent,
        showsBacking: Bool = true
    ) {
        self.systemImage = systemImage
        self.foregroundStyle = foregroundStyle
        self.showsBacking = showsBacking
    }

    public var body: some View {
        let icon = Image(systemName: systemImage)
            .font(.title3.weight(.semibold))
            .foregroundStyle(foregroundStyle)

        if showsBacking {
            icon
                .padding(7)
                .background(.ultraThinMaterial, in: .circle)
                .padding(6)
        } else {
            icon
        }
    }
}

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

public struct REEDRow<Leading: View, Content: View, Trailing: View>: View {
    public var alignment: VerticalAlignment
    public var spacing: CGFloat
    public var horizontalPadding: CGFloat
    public var verticalPadding: CGFloat
    private let leading: Leading
    private let content: Content
    private let trailing: Trailing

    public init(
        alignment: VerticalAlignment = .center,
        spacing: CGFloat = REEDSpacing.md,
        horizontalPadding: CGFloat = REEDSpacing.md,
        verticalPadding: CGFloat = REEDSpacing.sm,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder content: () -> Content,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.leading = leading()
        self.content = content()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: alignment, spacing: spacing) {
            leading
            content
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .contentShape(.rect)
    }
}

public extension REEDRow where Trailing == EmptyView {
    init(
        alignment: VerticalAlignment = .top,
        spacing: CGFloat = REEDSpacing.md,
        horizontalPadding: CGFloat = REEDSpacing.md,
        verticalPadding: CGFloat = 10,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            alignment: alignment,
            spacing: spacing,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            leading: leading,
            content: content,
            trailing: {
                EmptyView()
            }
        )
    }
}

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

public struct REEDTile<Backdrop: View, Caption: View>: View {
    public var aspectRatio: CGFloat
    public var progress: Double?
    public var progressColor: Color
    public var showsEmptyProgress: Bool
    public var showsFade: Bool
    private let backdrop: Backdrop
    private let caption: Caption

    public init(
        aspectRatio: CGFloat = REEDMetrics.cardAspect,
        progress: Double? = nil,
        progressColor: Color = REEDColor.accent,
        showsEmptyProgress: Bool = false,
        showsFade: Bool = true,
        @ViewBuilder backdrop: () -> Backdrop,
        @ViewBuilder caption: () -> Caption
    ) {
        self.aspectRatio = aspectRatio
        self.progress = progress
        self.progressColor = progressColor
        self.showsEmptyProgress = showsEmptyProgress
        self.showsFade = showsFade
        self.backdrop = backdrop()
        self.caption = caption()
    }

    public var body: some View {
        let tileShape = RoundedRectangle(cornerRadius: REEDRadius.tile, style: .continuous)

        SingleCardInSlotLayout(aspectRatio: aspectRatio) {
            Color.clear
                .overlay {
                    backdrop
                }
                .overlay {
                    if showsFade {
                        LinearGradient(
                            stops: REEDTileGradient.fade,
                            startPoint: UnitPoint(x: 0.5, y: 0.35),
                            endPoint: .bottom
                        )
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    caption
                        .reedCaptionPill(
                            progress: progress,
                            progressColor: progressColor,
                            showsEmptyProgress: showsEmptyProgress
                        )
                }
                .reedCardShell(in: tileShape)
        }
    }
}

public struct REEDMatchWell<Content: View>: View {
    public var cornerRadius: CGFloat
    public var aspectRatio: CGFloat?
    private let content: Content

    public init(
        cornerRadius: CGFloat = REEDRadius.tile,
        aspectRatio: CGFloat? = REEDMetrics.cardAspect,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.aspectRatio = aspectRatio
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let card = content
            .padding(REEDMetrics.cardPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                shape.fill(
                    REEDColor.wellFill.shadow(
                        .inner(color: REEDColor.wellShadow, radius: 4, x: 0, y: 1.5)
                    )
                )
            }
            .clipShape(shape)
            .contentShape(shape)

        if let aspectRatio {
            SingleCardInSlotLayout(aspectRatio: aspectRatio) {
                card
            }
        } else {
            card
        }
    }
}

public extension View {
    func reedCaptionPill(
        progress: Double? = nil,
        progressColor: Color = REEDColor.accent,
        showsEmptyProgress: Bool = false
    ) -> some View {
        let bottomCaptionPadding = (showsEmptyProgress || (progress ?? 0) > 0)
            ? REEDMetrics.progressClearance - (REEDMetrics.cardPadding - 2)
            : 0

        return padding(REEDMetrics.cardPadding - 2)
            .padding(.bottom, bottomCaptionPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: REEDRadius.caption))
            .reedProgressLine(
                progress,
                cornerRadius: REEDRadius.caption,
                color: progressColor,
                showsEmpty: showsEmptyProgress
            )
            .padding(REEDMetrics.captionInset)
    }
}

public struct REEDCollectionCaption: View {
    public let title: String
    public let count: Int
    public var aspectRatio: CGFloat

    public init(
        title: String,
        count: Int,
        aspectRatio: CGFloat = REEDMetrics.cardAspect
    ) {
        self.title = title
        self.count = count
        self.aspectRatio = aspectRatio
    }

    public var body: some View {
        CollectionCaptionWidthLayout {
            VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                Text(count, format: .number)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(REEDColor.metaText)
                    .monospacedDigit()
                    .lineLimit(1)
                Text(title)
                    .font(REEDTypography.cardTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .reedCaptionPill()
        }
    }
}

private struct CollectionCaptionWidthLayout: Layout {
    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let pill = subviews.first else {
            return
        }
        let pillWidth = REEDMetrics.captionWidth(in: bounds.width)
        let measured = pill.sizeThatFits(ProposedViewSize(width: pillWidth, height: bounds.height))
        pill.place(
            at: CGPoint(x: bounds.midX - pillWidth / 2, y: bounds.maxY - measured.height),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: pillWidth, height: measured.height)
        )
    }
}

private extension View {
    func reedCardShell(in shape: RoundedRectangle) -> some View {
        background(shape.fill(REEDColor.plateTint))
            .clipShape(shape)
            .overlay {
                shape.stroke(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .contentShape(shape)
    }
}

public struct REEDCardThumbnail<Content: View>: View {
    public let width: CGFloat
    public var aspectRatio: CGFloat
    private let content: Content

    public init(
        width: CGFloat,
        aspectRatio: CGFloat = REEDMetrics.cardAspect,
        @ViewBuilder content: () -> Content
    ) {
        self.width = width
        self.aspectRatio = aspectRatio
        self.content = content()
    }

    public var body: some View {
        let cardSize = REEDCollectionStack<EmptyView>.cardSize(
            forWidth: width,
            aspectRatio: aspectRatio
        )
        let tileShape = RoundedRectangle(
            cornerRadius: REEDRadius.scaledTile(forWidth: width),
            style: .continuous
        )

        content
            .frame(width: cardSize.width, height: cardSize.height)
            .reedCardShell(in: tileShape)
    }
}

private struct SingleCardInSlotLayout: Layout {
    let aspectRatio: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let slotWidth = REEDMetrics.cardWidth(in: proposal.width ?? REEDMetrics.cardIdealWidth)
        return REEDCollectionStack<EmptyView>.cardSize(forWidth: slotWidth, aspectRatio: aspectRatio)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let cardProposal = ProposedViewSize(bounds.size)
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: cardProposal)
        }
    }
}

private enum REEDTileGradient {
    static let fade: [Gradient.Stop] = (0 ... 12).map { stepIndex in
        let normalizedStep = Double(stepIndex) / 12
        let smoothOpacity = normalizedStep * normalizedStep * (3 - 2 * normalizedStep)
        return Gradient.Stop(color: REEDColor.plateTint.opacity(smoothOpacity), location: normalizedStep)
    }
}

public struct REEDTileCard<Content: View>: View {
    public var progress: Double?
    public var progressColor: Color
    public var aspectRatio: CGFloat?
    private let content: Content

    public init(
        progress: Double? = nil,
        progressColor: Color = REEDColor.accent,
        aspectRatio: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.progress = progress
        self.progressColor = progressColor
        self.aspectRatio = aspectRatio
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: REEDRadius.tile, style: .continuous)
        let card = content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(REEDMetrics.cardPadding)
            .padding(.bottom, (progress ?? 0) > 0 ? REEDMetrics.progressClearance - REEDMetrics.cardPadding : 0)
            .reedProgressLine(progress, cornerRadius: REEDRadius.tile, color: progressColor)
            .reedCardShell(in: shape)

        if let aspectRatio {
            SingleCardInSlotLayout(aspectRatio: aspectRatio) {
                card
            }
        } else {
            card
        }
    }
}

public struct REEDFanCardTransform: Equatable, Sendable {
    public let degrees: Double
    public let offset: CGSize

    public init(degrees: Double, offset: CGSize) {
        self.degrees = degrees
        self.offset = offset
    }
}

public struct REEDCollectionStack<Front: View>: View {
    public nonisolated static var fanTransforms: [REEDFanCardTransform] {
        [
            REEDFanCardTransform(degrees: -4, offset: CGSize(width: -6, height: 3)),
            REEDFanCardTransform(degrees: 0, offset: CGSize(width: 0, height: -3)),
            REEDFanCardTransform(degrees: 5, offset: CGSize(width: 6, height: -3)),
        ]
    }

    public nonisolated static var singleCardTransform: REEDFanCardTransform {
        REEDFanCardTransform(degrees: -3, offset: .zero)
    }

    public var aspectRatio: CGFloat
    public var cardWidth: CGFloat?
    public var showsBackingSheets: Bool
    private let front: Front

    public init(
        aspectRatio: CGFloat = REEDMetrics.cardAspect,
        cardWidth: CGFloat? = nil,
        showsBackingSheets: Bool = true,
        @ViewBuilder front: () -> Front
    ) {
        self.aspectRatio = aspectRatio
        self.cardWidth = cardWidth
        self.showsBackingSheets = showsBackingSheets
        self.front = front()
    }

    public var body: some View {
        let tileShape = RoundedRectangle(cornerRadius: REEDRadius.tile, style: .continuous)
        let activeTransforms = showsBackingSheets ? Self.fanTransforms : [Self.singleCardTransform]

        CollectionFanLayout(
            aspectRatio: aspectRatio,
            explicitCardWidth: cardWidth,
            transforms: activeTransforms
        ) {
            if showsBackingSheets {
                backingSheet(shape: tileShape, depth: 2)
                    .rotationEffect(.degrees(Self.fanTransforms[2].degrees))
                backingSheet(shape: tileShape, depth: 1)
                    .rotationEffect(.degrees(Self.fanTransforms[1].degrees))
            }
            front
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .reedCardShell(in: tileShape)
                .rotationEffect(.degrees(activeTransforms[0].degrees))
        }
    }

    private func backingSheet(shape: RoundedRectangle, depth: Int) -> some View {
        shape
            .fill(REEDColor.stackCardTint(depth: depth))
            .overlay {
                shape.stroke(.primary.opacity(0.08), lineWidth: 0.5)
            }
    }

    public nonisolated static func cardSize(
        forWidth width: CGFloat,
        aspectRatio: CGFloat = REEDMetrics.cardAspect
    ) -> CGSize {
        let safeWidth = max(width, 0)
        let safeAspect = max(aspectRatio, 0.01)
        return CGSize(width: safeWidth, height: safeWidth / safeAspect)
    }

    public nonisolated static func boundingSize(
        for cardSize: CGSize,
        showsBackingSheets: Bool = true
    ) -> CGSize {
        let transforms = showsBackingSheets ? fanTransforms : [singleCardTransform]
        return fanMetrics(for: cardSize, transforms: transforms).size
    }

    public nonisolated static func maxCardWidth(
        fitting availableWidth: CGFloat,
        aspectRatio: CGFloat = REEDMetrics.cardAspect
    ) -> CGFloat {
        REEDFanGeometry.maxCardWidth(fitting: availableWidth, aspectRatio: aspectRatio)
    }

    fileprivate nonisolated static func fanMetrics(
        for cardSize: CGSize,
        transforms: [REEDFanCardTransform]
    ) -> (size: CGSize, centerOffset: CGSize) {
        REEDFanGeometry.metrics(for: cardSize, transforms: transforms)
    }
}

private enum REEDFanGeometry {
    struct PrecomputedTransform: Sendable {
        let offset: CGSize
        let absCos: CGFloat
        let absSin: CGFloat
    }

    nonisolated static let fanTransforms = REEDCollectionStack<EmptyView>.fanTransforms
    nonisolated static let singleTransform = REEDCollectionStack<EmptyView>.singleCardTransform

    nonisolated static let precomputedFan: [PrecomputedTransform] = fanTransforms.map { transform in
        let radians = transform.degrees * .pi / 180
        return PrecomputedTransform(
            offset: transform.offset,
            absCos: abs(cos(radians)),
            absSin: abs(sin(radians))
        )
    }

    nonisolated static let precomputedSingle: [PrecomputedTransform] = {
        let radians = singleTransform.degrees * .pi / 180
        return [
            PrecomputedTransform(
                offset: singleTransform.offset,
                absCos: abs(cos(radians)),
                absSin: abs(sin(radians))
            )
        ]
    }()

    nonisolated static func maxCardWidth(
        fitting availableWidth: CGFloat,
        aspectRatio: CGFloat
    ) -> CGFloat {
        guard availableWidth > 0 else {
            return 0
        }
        let safeAspect = max(aspectRatio, 0.01)
        var maxWidth = CGFloat.infinity
        for rightCard in precomputedFan {
            let rightSlope = (rightCard.absCos + rightCard.absSin / safeAspect) / 2
            for leftCard in precomputedFan {
                let leftSlope = (leftCard.absCos + leftCard.absSin / safeAspect) / 2
                let spanSlope = rightSlope + leftSlope
                guard spanSlope > 0 else {
                    continue
                }
                let baseSpan = rightCard.offset.width - leftCard.offset.width
                let candidateWidth = (availableWidth - baseSpan) / spanSlope
                maxWidth = min(maxWidth, candidateWidth)
            }
        }
        return max(maxWidth, 0)
    }

    nonisolated static func metrics(
        for cardSize: CGSize,
        transforms: [REEDFanCardTransform]
    ) -> (size: CGSize, centerOffset: CGSize) {
        guard !transforms.isEmpty else {
            return (.zero, .zero)
        }
        let precomputed: [PrecomputedTransform]
        if transforms == fanTransforms {
            precomputed = precomputedFan
        } else if transforms.count == 1 && transforms[0] == singleTransform {
            precomputed = precomputedSingle
        } else {
            precomputed = transforms.map { transform in
                let radians = transform.degrees * .pi / 180
                return PrecomputedTransform(
                    offset: transform.offset,
                    absCos: abs(cos(radians)),
                    absSin: abs(sin(radians))
                )
            }
        }
        var minX = CGFloat.infinity
        var maxX = -CGFloat.infinity
        var minY = CGFloat.infinity
        var maxY = -CGFloat.infinity

        for transform in precomputed {
            let halfWidth = (cardSize.width * transform.absCos + cardSize.height * transform.absSin) / 2
            let halfHeight = (cardSize.width * transform.absSin + cardSize.height * transform.absCos) / 2
            minX = min(minX, transform.offset.width - halfWidth)
            maxX = max(maxX, transform.offset.width + halfWidth)
            minY = min(minY, transform.offset.height - halfHeight)
            maxY = max(maxY, transform.offset.height + halfHeight)
        }

        let boxSize = CGSize(width: max(maxX - minX, 0), height: max(maxY - minY, 0))
        let centerOffset = CGSize(width: -(minX + maxX) / 2, height: -(minY + maxY) / 2)
        return (boxSize, centerOffset)
    }
}

public struct REEDCardVignette: View {
    public var cornerRadius: CGFloat
    public var lineWidth: CGFloat
    public var blurRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    public init(
        cornerRadius: CGFloat = REEDRadius.tile,
        lineWidth: CGFloat = 20,
        blurRadius: CGFloat = 12
    ) {
        self.cornerRadius = cornerRadius
        self.lineWidth = lineWidth
        self.blurRadius = blurRadius
    }

    public var body: some View {
        let scale = max(displayScale, 1)
        let isDark = colorScheme == .dark
        let slice = Self.nineSlice(
            isDark: isDark,
            cornerRadius: cornerRadius,
            lineWidth: lineWidth,
            blurRadius: blurRadius,
            scale: scale
        )
        Group {
            if let slice {
                Image(decorative: slice.image, scale: scale)
                    .resizable(
                        capInsets: EdgeInsets(
                            top: slice.capInset,
                            leading: slice.capInset,
                            bottom: slice.capInset,
                            trailing: slice.capInset
                        ),
                        resizingMode: .stretch
                    )
            }
        }
        .allowsHitTesting(false)
    }

    public struct NineSlice: @unchecked Sendable {
        public let image: CGImage
        public let capInset: CGFloat
        public let contentsCenter: CGRect
    }

    private struct CacheKey: Hashable {
        let isDark: Bool
        let cornerRadius: Int
        let lineWidth: Int
        let blurRadius: Int
        let scale: Int
    }

    private static let cacheLock = NSLock()
    private static var cache: [CacheKey: NineSlice] = [:]
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    public static func nineSlice(
        isDark: Bool,
        cornerRadius: CGFloat = REEDRadius.tile,
        lineWidth: CGFloat = 20,
        blurRadius: CGFloat = 12,
        scale: CGFloat = 2
    ) -> NineSlice? {
        let roundedScale = max(Int(scale.rounded()), 1)
        let key = CacheKey(
            isDark: isDark,
            cornerRadius: Int(cornerRadius.rounded()),
            lineWidth: Int(lineWidth.rounded()),
            blurRadius: Int(blurRadius.rounded()),
            scale: roundedScale
        )
        cacheLock.lock()
        if let existing = cache[key] {
            cacheLock.unlock()
            return existing
        }
        cacheLock.unlock()

        let scaleFloat = CGFloat(roundedScale)
        let capInset = ceil(max(cornerRadius, lineWidth / 2 + blurRadius * 2.5))
        let stretchSpan: CGFloat = 8
        let logicalSize = capInset * 2 + stretchSpan
        let pixelSize = Int(logicalSize * scaleFloat)
        let padPoints = ceil(blurRadius * 2 + lineWidth)
        let canvasLogicalSize = logicalSize + padPoints * 2
        let canvasPixels = Int(canvasLogicalSize * scaleFloat)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let strokeContext = CGContext(
            data: nil,
            width: canvasPixels,
            height: canvasPixels,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        strokeContext.scaleBy(x: scaleFloat, y: scaleFloat)
        let rect = CGRect(x: padPoints, y: padPoints, width: logicalSize, height: logicalSize)
        let path = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: rect).cgPath
        let white = isDark ? REEDColor.darkCardWhite : REEDColor.lightCardWhite
        let alpha = isDark ? REEDColor.darkCardVignetteAlpha : REEDColor.lightCardVignetteAlpha
        strokeContext.setStrokeColor(CGColor(gray: white, alpha: alpha))
        strokeContext.setLineWidth(lineWidth)
        strokeContext.addPath(path)
        strokeContext.strokePath()

        guard let unblurred = strokeContext.makeImage(),
              let filter = CIFilter(name: "CIGaussianBlur") else {
            return nil
        }
        let ciInput = CIImage(cgImage: unblurred)
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(blurRadius * scaleFloat, forKey: kCIInputRadiusKey)
        let cropRect = CGRect(
            x: padPoints * scaleFloat,
            y: padPoints * scaleFloat,
            width: CGFloat(pixelSize),
            height: CGFloat(pixelSize)
        )
        guard let blurredCI = filter.outputImage?.cropped(to: cropRect),
              let blurredCG = ciContext.createCGImage(blurredCI, from: cropRect),
              let finalContext = CGContext(
                data: nil,
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
              ) else {
            return nil
        }

        finalContext.scaleBy(x: scaleFloat, y: scaleFloat)
        let clipRect = CGRect(x: 0, y: 0, width: logicalSize, height: logicalSize)
        let clipPath = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: clipRect).cgPath
        finalContext.addPath(clipPath)
        finalContext.clip()
        finalContext.draw(blurredCG, in: clipRect)

        guard let finalImage = finalContext.makeImage() else {
            return nil
        }
        let normalizedCap = capInset / logicalSize
        let normalizedSpan = stretchSpan / logicalSize
        let slice = NineSlice(
            image: finalImage,
            capInset: capInset,
            contentsCenter: CGRect(x: normalizedCap, y: normalizedCap, width: normalizedSpan, height: normalizedSpan)
        )
        cacheLock.lock()
        cache[key] = slice
        cacheLock.unlock()
        return slice
    }
}

private struct CollectionFanLayout: Layout {
    let aspectRatio: CGFloat
    let explicitCardWidth: CGFloat?
    let transforms: [REEDFanCardTransform]

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let cardSize = resolvedCardSize(for: proposal.width)
        let box = REEDCollectionStack<EmptyView>.boundingSize(for: cardSize, showsBackingSheets: true)
        return CGSize(width: proposal.width ?? box.width, height: box.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let cardSize = resolvedCardSize(for: bounds.width)
        let metrics = REEDCollectionStack<EmptyView>.fanMetrics(
            for: cardSize,
            transforms: REEDCollectionStack<EmptyView>.fanTransforms
        )
        let orderedTransforms = Array(transforms.reversed())
        let cardProposal = ProposedViewSize(cardSize)

        for (index, subview) in subviews.enumerated() {
            let transform = index < orderedTransforms.count ? orderedTransforms[index] : orderedTransforms[0]
            let center = CGPoint(
                x: bounds.midX + metrics.centerOffset.width + transform.offset.width,
                y: bounds.midY + metrics.centerOffset.height + transform.offset.height
            )
            subview.place(at: center, anchor: .center, proposal: cardProposal)
        }
    }

    private func resolvedCardSize(for proposedWidth: CGFloat?) -> CGSize {
        let fittingWidth = proposedWidth.map { width in
            REEDCollectionStack<EmptyView>.maxCardWidth(fitting: width, aspectRatio: aspectRatio)
        }
        let chosenWidth: CGFloat
        if let explicitCardWidth, explicitCardWidth > 0 {
            if let fittingWidth {
                chosenWidth = min(explicitCardWidth, fittingWidth)
            } else {
                chosenWidth = explicitCardWidth
            }
        } else {
            chosenWidth = fittingWidth ?? REEDMetrics.cardIdealWidth
        }
        return REEDCollectionStack<EmptyView>.cardSize(forWidth: chosenWidth, aspectRatio: aspectRatio)
    }
}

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

public enum REEDStateMessagePlacement: Sendable {
    case screen
    case embedded
}

public struct REEDStateMessage<Description: View, Actions: View>: View {
    public let title: String
    public var systemImage: String
    public var placement: REEDStateMessagePlacement
    public let description: Description
    public let actions: Actions

    public init(
        _ title: String,
        systemImage: String,
        placement: REEDStateMessagePlacement = .screen,
        @ViewBuilder description: () -> Description,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.systemImage = systemImage
        self.placement = placement
        self.description = description()
        self.actions = actions()
    }

    public var body: some View {
        let content = VStack(
            alignment: .leading,
            spacing: placement == .screen ? REEDSpacing.md : REEDSpacing.sm
        ) {
            Image(systemName: systemImage)
                .font(.system(size: placement == .screen ? 36 : 28, weight: .medium))
                .foregroundStyle(REEDColor.metaText)

            VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                Text(title)
                    .font(placement == .screen ? .title3.weight(.semibold) : .headline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)

                if Description.self != EmptyView.self {
                    description
                        .font(placement == .screen ? .callout : .subheadline)
                        .foregroundStyle(REEDColor.metaText)
                        .multilineTextAlignment(.leading)
                }
            }

            if Actions.self != EmptyView.self {
                VStack(alignment: .leading, spacing: REEDSpacing.sm) {
                    actions
                }
                .font(.system(.body, design: .default))
                .padding(.top, placement == .screen ? REEDSpacing.xs : 0)
            }
        }
        .frame(maxWidth: placement == .screen ? 360 : .infinity, alignment: .leading)

        switch placement {
        case .screen:
            content
                .padding(.horizontal, REEDSpacing.gutter * 1.5)
                .padding(.vertical, REEDSpacing.section)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        case .embedded:
            content
                .padding(REEDMetrics.cardPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

extension REEDStateMessage where Description == Text {
    public init(
        _ title: String,
        systemImage: String,
        message: String,
        placement: REEDStateMessagePlacement = .screen,
        @ViewBuilder actions: () -> Actions
    ) {
        self.init(
            title,
            systemImage: systemImage,
            placement: placement,
            description: {
                Text(message)
            },
            actions: actions
        )
    }
}

extension REEDStateMessage where Description == EmptyView {
    public init(
        _ title: String,
        systemImage: String,
        placement: REEDStateMessagePlacement = .screen,
        @ViewBuilder actions: () -> Actions
    ) {
        self.init(
            title,
            systemImage: systemImage,
            placement: placement,
            description: {
                EmptyView()
            },
            actions: actions
        )
    }
}

extension REEDStateMessage where Description == Text, Actions == EmptyView {
    public init(
        _ title: String,
        systemImage: String,
        message: String,
        placement: REEDStateMessagePlacement = .screen
    ) {
        self.init(title, systemImage: systemImage, message: message, placement: placement) {
            EmptyView()
        }
    }
}

extension REEDStateMessage where Description == EmptyView, Actions == EmptyView {
    public init(
        _ title: String,
        systemImage: String,
        placement: REEDStateMessagePlacement = .screen
    ) {
        self.init(title, systemImage: systemImage, placement: placement) {
            EmptyView()
        }
    }
}

public struct REEDWidgetEmptyState: View {
    public let title: String
    public let systemImage: String

    public init(title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.sm) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

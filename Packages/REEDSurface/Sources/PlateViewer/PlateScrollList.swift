#if canImport(UIKit)
import REEDDesignSystem
import SwiftUI
import UIKit

public struct PlateScrollList<
    Item,
    ID: Hashable,
    Header: View,
    Row: View,
    Footer: View,
    Overlay: View,
    ContentModifier: ViewModifier
>: View {
    public let items: [Item]
    public let id: KeyPath<Item, ID>
    public var spacing: CGFloat
    public var horizontalPadding: CGFloat
    public var topPadding: CGFloat
    public var bottomPadding: CGFloat
    public var maxContentWidth: CGFloat?
    public var coordinateSpaceName: String?
    public var followID: ID?
    public var followAnchor: UnitPoint
    public var followAnimates: Bool
    public var onFollowComplete: (() -> Void)?
    public var tracksScrollTargets: Bool
    public var disablesScrollToTop: Bool
    public var onScrollViewReady: ((UIScrollView) -> Void)?
    public var onScrollInteract: (() -> Void)?
    public var onScrollEnd: (() -> Void)?
    public var onScrollInteractingChange: ((Bool) -> Void)?
    public var onBottomOverscrollChange: ((CGFloat) -> Void)?
    public var onVisibleIDsChange: (([ID]) -> Void)?
    public var onContentWidthChange: ((CGFloat) -> Void)?
    public var onProxyReady: ((ScrollViewProxy) -> Void)?
    public var contentModifier: ContentModifier
    @ViewBuilder public let header: () -> Header
    @ViewBuilder public let row: (Item) -> Row
    @ViewBuilder public let footer: () -> Footer
    @ViewBuilder public let contentOverlay: () -> Overlay

    public init(
        items: [Item],
        id: KeyPath<Item, ID>,
        spacing: CGFloat = REEDSpacing.gap,
        horizontalPadding: CGFloat = REEDSpacing.gutter,
        topPadding: CGFloat = REEDSpacing.gap,
        bottomPadding: CGFloat = REEDSpacing.gap,
        maxContentWidth: CGFloat? = nil,
        coordinateSpaceName: String? = nil,
        followID: ID? = nil,
        followAnchor: UnitPoint = .center,
        followAnimates: Bool = true,
        onFollowComplete: (() -> Void)? = nil,
        tracksScrollTargets: Bool = false,
        disablesScrollToTop: Bool = false,
        onScrollViewReady: ((UIScrollView) -> Void)? = nil,
        onScrollInteract: (() -> Void)? = nil,
        onScrollEnd: (() -> Void)? = nil,
        onScrollInteractingChange: ((Bool) -> Void)? = nil,
        onBottomOverscrollChange: ((CGFloat) -> Void)? = nil,
        onVisibleIDsChange: (([ID]) -> Void)? = nil,
        onContentWidthChange: ((CGFloat) -> Void)? = nil,
        onProxyReady: ((ScrollViewProxy) -> Void)? = nil,
        contentModifier: ContentModifier,
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder row: @escaping (Item) -> Row,
        @ViewBuilder footer: @escaping () -> Footer,
        @ViewBuilder contentOverlay: @escaping () -> Overlay
    ) {
        self.items = items
        self.id = id
        self.spacing = spacing
        self.horizontalPadding = horizontalPadding
        self.topPadding = topPadding
        self.bottomPadding = bottomPadding
        self.maxContentWidth = maxContentWidth
        self.coordinateSpaceName = coordinateSpaceName
        self.followID = followID
        self.followAnchor = followAnchor
        self.followAnimates = followAnimates
        self.onFollowComplete = onFollowComplete
        self.tracksScrollTargets = tracksScrollTargets
        self.disablesScrollToTop = disablesScrollToTop
        self.onScrollViewReady = onScrollViewReady
        self.onScrollInteract = onScrollInteract
        self.onScrollEnd = onScrollEnd
        self.onScrollInteractingChange = onScrollInteractingChange
        self.onBottomOverscrollChange = onBottomOverscrollChange
        self.onVisibleIDsChange = onVisibleIDsChange
        self.onContentWidthChange = onContentWidthChange
        self.onProxyReady = onProxyReady
        self.contentModifier = contentModifier
        self.header = header
        self.row = row
        self.footer = footer
        self.contentOverlay = contentOverlay
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: spacing) {
                    header()
                    ForEach(items, id: id) { item in
                        row(item)
                            .id(item[keyPath: id])
                    }
                    footer()
                }
                .modifier(ScrollTargetLayoutModifier(enabled: tracksScrollTargets))
                .modifier(ContentWidthModifier(onChange: onContentWidthChange))
                .padding(.horizontal, horizontalPadding)
                .padding(.top, topPadding)
                .padding(.bottom, bottomPadding)
                .frame(maxWidth: maxContentWidth ?? .infinity)
                .frame(maxWidth: .infinity)
                .modifier(contentModifier)
                .overlay {
                    contentOverlay()
                }
                .background {
                    if disablesScrollToTop || onScrollViewReady != nil || onBottomOverscrollChange != nil {
                        ScrollToTopDisabler(
                            disablesScrollToTop: disablesScrollToTop,
                            onScrollViewReady: onScrollViewReady,
                            onBottomOverscrollChange: onBottomOverscrollChange
                        )
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                    }
                }
                .modifier(CoordinateSpaceModifier(name: coordinateSpaceName))
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .onAppear {
                onProxyReady?(proxy)
            }
            .task(id: followID) {
                guard let targetID = followID else {
                    return
                }
                await Task.yield()
                if followAnimates {
                    withAnimation(.snappy(duration: 0.25)) {
                        proxy.scrollTo(targetID, anchor: followAnchor)
                    }
                } else {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo(targetID, anchor: followAnchor)
                    }
                }
                await Task.yield()
                await Task.yield()
                onFollowComplete?()
            }
            .onScrollPhaseChange { previousPhase, nextPhase in
                if nextPhase == .interacting {
                    onScrollInteract?()
                }
                if previousPhase != .interacting, nextPhase == .interacting {
                    onScrollInteractingChange?(true)
                }
                if previousPhase == .interacting, nextPhase != .interacting {
                    onScrollInteractingChange?(false)
                    onScrollEnd?()
                }
            }
            .modifier(VisibleIDsModifier(onChange: onVisibleIDsChange))
        }
    }
}

public extension PlateScrollList where ContentModifier == EmptyModifier {
    init(
        items: [Item],
        id: KeyPath<Item, ID>,
        spacing: CGFloat = REEDSpacing.gap,
        horizontalPadding: CGFloat = REEDSpacing.gutter,
        topPadding: CGFloat = REEDSpacing.gap,
        bottomPadding: CGFloat = REEDSpacing.gap,
        maxContentWidth: CGFloat? = nil,
        coordinateSpaceName: String? = nil,
        followID: ID? = nil,
        followAnchor: UnitPoint = .center,
        followAnimates: Bool = true,
        onFollowComplete: (() -> Void)? = nil,
        tracksScrollTargets: Bool = false,
        disablesScrollToTop: Bool = false,
        onScrollViewReady: ((UIScrollView) -> Void)? = nil,
        onScrollInteract: (() -> Void)? = nil,
        onScrollEnd: (() -> Void)? = nil,
        onScrollInteractingChange: ((Bool) -> Void)? = nil,
        onBottomOverscrollChange: ((CGFloat) -> Void)? = nil,
        onVisibleIDsChange: (([ID]) -> Void)? = nil,
        onContentWidthChange: ((CGFloat) -> Void)? = nil,
        onProxyReady: ((ScrollViewProxy) -> Void)? = nil,
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder row: @escaping (Item) -> Row,
        @ViewBuilder footer: @escaping () -> Footer,
        @ViewBuilder contentOverlay: @escaping () -> Overlay
    ) {
        self.init(
            items: items,
            id: id,
            spacing: spacing,
            horizontalPadding: horizontalPadding,
            topPadding: topPadding,
            bottomPadding: bottomPadding,
            maxContentWidth: maxContentWidth,
            coordinateSpaceName: coordinateSpaceName,
            followID: followID,
            followAnchor: followAnchor,
            followAnimates: followAnimates,
            onFollowComplete: onFollowComplete,
            tracksScrollTargets: tracksScrollTargets,
            disablesScrollToTop: disablesScrollToTop,
            onScrollViewReady: onScrollViewReady,
            onScrollInteract: onScrollInteract,
            onScrollEnd: onScrollEnd,
            onScrollInteractingChange: onScrollInteractingChange,
            onBottomOverscrollChange: onBottomOverscrollChange,
            onVisibleIDsChange: onVisibleIDsChange,
            onContentWidthChange: onContentWidthChange,
            onProxyReady: onProxyReady,
            contentModifier: EmptyModifier(),
            header: header,
            row: row,
            footer: footer,
            contentOverlay: contentOverlay
        )
    }
}

public extension PlateScrollList where Item: Identifiable, ID == Item.ID, Header == EmptyView, Footer == EmptyView, Overlay == EmptyView, ContentModifier == EmptyModifier {
    init(
        items: [Item],
        spacing: CGFloat = REEDSpacing.gap,
        horizontalPadding: CGFloat = REEDSpacing.gutter,
        topPadding: CGFloat = REEDSpacing.gap,
        bottomPadding: CGFloat = REEDSpacing.gap,
        followID: ID? = nil,
        followAnchor: UnitPoint = .center,
        onScrollInteract: (() -> Void)? = nil,
        @ViewBuilder row: @escaping (Item) -> Row
    ) {
        self.init(
            items: items,
            id: \.id,
            spacing: spacing,
            horizontalPadding: horizontalPadding,
            topPadding: topPadding,
            bottomPadding: bottomPadding,
            maxContentWidth: nil,
            coordinateSpaceName: nil,
            followID: followID,
            followAnchor: followAnchor,
            onFollowComplete: nil,
            tracksScrollTargets: false,
            onScrollInteract: onScrollInteract,
            onScrollEnd: nil,
            onBottomOverscrollChange: nil,
            onVisibleIDsChange: nil,
            onContentWidthChange: nil,
            onProxyReady: nil,
            contentModifier: EmptyModifier(),
            header: {
                EmptyView()
            },
            row: row,
            footer: {
                EmptyView()
            },
            contentOverlay: {
                EmptyView()
            }
        )
    }
}

private struct ScrollTargetLayoutModifier: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.scrollTargetLayout()
        } else {
            content
        }
    }
}

private struct CoordinateSpaceModifier: ViewModifier {
    let name: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let name {
            content.coordinateSpace(.named(name))
        } else {
            content
        }
    }
}

private struct ContentWidthModifier: ViewModifier {
    let onChange: ((CGFloat) -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let onChange {
            content.onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                onChange(width)
            }
        } else {
            content
        }
    }
}

private struct VisibleIDsModifier<ID: Hashable>: ViewModifier {
    let onChange: (([ID]) -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let onChange {
            content.onScrollTargetVisibilityChange(idType: ID.self, threshold: 0.01) { ids in
                onChange(ids)
            }
        } else {
            content
        }
    }
}

public extension View {
    func reedRowFrame(
        active: Bool,
        in coordinateSpace: String,
        onChange: @escaping (CGRect) -> Void
    ) -> some View {
        overlay {
            if active {
                Color.clear
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named(coordinateSpace))
                    } action: { frame in
                        onChange(frame)
                    }
                    .allowsHitTesting(false)
            }
        }
    }
}
#endif

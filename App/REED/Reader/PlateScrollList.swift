import REEDDesignSystem
import SwiftUI

struct PlateScrollList<Item, ID: Hashable, Header: View, Row: View, Footer: View, Overlay: View>: View {
    let items: [Item]
    let id: KeyPath<Item, ID>
    var spacing: CGFloat = REEDSpacing.gap
    var horizontalPadding: CGFloat = REEDSpacing.gutter
    var topPadding: CGFloat = REEDSpacing.gap
    var bottomPadding: CGFloat = REEDSpacing.gap
    var maxContentWidth: CGFloat?
    var coordinateSpaceName: String?
    var followID: ID?
    var followAnchor: UnitPoint = .center
    var tracksScrollTargets = false
    var onScrollInteract: (() -> Void)?
    var onVisibleIDsChange: (([ID]) -> Void)?
    var onContentWidthChange: ((CGFloat) -> Void)?
    var onProxyReady: ((ScrollViewProxy) -> Void)?
    @ViewBuilder let header: () -> Header
    @ViewBuilder let row: (Item) -> Row
    @ViewBuilder let footer: () -> Footer
    @ViewBuilder let contentOverlay: () -> Overlay

    var body: some View {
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
                .overlay {
                    contentOverlay()
                }
                .modifier(CoordinateSpaceModifier(name: coordinateSpaceName))
            }
            .onAppear {
                onProxyReady?(proxy)
            }
            .onChange(of: followID, initial: true) { _, targetID in
                guard let targetID else {
                    return
                }
                withAnimation(.snappy(duration: 0.3)) {
                    proxy.scrollTo(targetID, anchor: followAnchor)
                }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting {
                    onScrollInteract?()
                }
            }
            .modifier(VisibleIDsModifier(onChange: onVisibleIDsChange))
        }
    }
}

extension PlateScrollList where Item: Identifiable, ID == Item.ID, Header == EmptyView, Footer == EmptyView, Overlay == EmptyView {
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
            tracksScrollTargets: false,
            onScrollInteract: onScrollInteract,
            onVisibleIDsChange: nil,
            onContentWidthChange: nil,
            onProxyReady: nil,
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

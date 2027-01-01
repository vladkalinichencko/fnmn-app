import REEDDesignSystem
import SwiftUI
import Textual
import UIKit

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
    var followAnimates = true
    var onFollowComplete: (() -> Void)?
    var tracksScrollTargets = false
    var tracksTextLines = false
    var disablesScrollToTop = false
    var onScrollViewReady: ((UIScrollView) -> Void)?
    var onScrollInteract: (() -> Void)?
    var onScrollEnd: (() -> Void)?
    var onScrollInteractingChange: ((Bool) -> Void)?
    var onBottomOverscrollChange: ((CGFloat) -> Void)?
    var onVisibleIDsChange: (([ID]) -> Void)?
    var onContentWidthChange: ((CGFloat) -> Void)?
    var onTextLinesChange: (([ClosedRange<CGFloat>]) -> Void)?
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
                .modifier(TextLinesListModifier(isActive: tracksTextLines, onChange: onTextLinesChange))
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
            onFollowComplete: nil,
            tracksScrollTargets: false,
            onScrollInteract: onScrollInteract,
            onScrollEnd: nil,
            onBottomOverscrollChange: nil,
            onVisibleIDsChange: nil,
            onContentWidthChange: nil,
            onTextLinesChange: nil,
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

private struct TextLinesListModifier: ViewModifier {
    let isActive: Bool
    let onChange: (([ClosedRange<CGFloat>]) -> Void)?

    func body(content: Content) -> some View {
        content.textual.onTextLinesChange(isActive: isActive) { lines in
            onChange?(lines)
        }
    }
}

extension View {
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

func scrollViewBottomOverscroll(
    contentOffsetY: CGFloat,
    contentHeight: CGFloat,
    boundsHeight: CGFloat,
    topInset: CGFloat,
    bottomInset: CGFloat
) -> CGFloat {
    let minOffsetY = -topInset
    let maxOffsetY = max(contentHeight + bottomInset - boundsHeight, minOffsetY)
    return max(contentOffsetY - maxOffsetY, 0)
}

private struct ScrollToTopDisabler: UIViewRepresentable {
    let disablesScrollToTop: Bool
    let onScrollViewReady: ((UIScrollView) -> Void)?
    let onBottomOverscrollChange: ((CGFloat) -> Void)?

    func makeUIView(context: Context) -> DisablerView {
        DisablerView()
    }

    func updateUIView(_ uiView: DisablerView, context: Context) {
        uiView.disablesScrollToTop = disablesScrollToTop
        uiView.onScrollViewReady = onScrollViewReady
        uiView.onBottomOverscrollChange = onBottomOverscrollChange
        uiView.configureScrollView()
    }

    final class DisablerView: UIView {
        var disablesScrollToTop = false
        var onScrollViewReady: ((UIScrollView) -> Void)?
        var onBottomOverscrollChange: ((CGFloat) -> Void)? {
            didSet {
                updateOverscrollObservation()
            }
        }
        private weak var configuredScrollView: UIScrollView?
        private var offsetObservation: NSKeyValueObservation?
        private var lastOverscroll: CGFloat = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            configureScrollView()
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            configureScrollView()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            configureScrollView()
        }

        func configureScrollView() {
            var ancestor = superview
            while let current = ancestor {
                if let scrollView = current as? UIScrollView {
                    if disablesScrollToTop {
                        scrollView.scrollsToTop = false
                    }
                    if configuredScrollView !== scrollView {
                        configuredScrollView = scrollView
                        lastOverscroll = 0
                        onScrollViewReady?(scrollView)
                        updateOverscrollObservation()
                    }
                    return
                }
                ancestor = current.superview
            }
        }

        private func updateOverscrollObservation() {
            guard onBottomOverscrollChange != nil, let scrollView = configuredScrollView else {
                offsetObservation?.invalidate()
                offsetObservation = nil
                return
            }
            guard offsetObservation == nil else {
                return
            }
            offsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] activeScroll, _ in
                MainActor.assumeIsolated {
                    guard let self, let callback = self.onBottomOverscrollChange else {
                        return
                    }
                    let overscroll = scrollViewBottomOverscroll(
                        contentOffsetY: activeScroll.contentOffset.y,
                        contentHeight: activeScroll.contentSize.height,
                        boundsHeight: activeScroll.bounds.height,
                        topInset: activeScroll.adjustedContentInset.top,
                        bottomInset: activeScroll.adjustedContentInset.bottom
                    )
                    if abs(overscroll - self.lastOverscroll) >= 0.25 || (overscroll == 0 && self.lastOverscroll != 0) {
                        self.lastOverscroll = overscroll
                        callback(overscroll)
                    }
                }
            }
        }
    }
}

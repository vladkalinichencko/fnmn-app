import CardSurface
import REEDCore
import REEDDesignSystem
import SwiftUI
import UIKit

enum GridSectionContent: Hashable {
    case cards([GridCard])
    case custom(id: String)
}

struct GridSectionModel: Hashable, Identifiable {
    let id: String
    let title: String?
    let cards: [GridCard]
}

struct CardGrid<TopContent: View, BottomContent: View, HeaderAccessory: View>: UIViewControllerRepresentable {
    let sections: [GridSectionModel]
    let library: LibraryModel
    var onSelect: (GridCard) -> Void
    var onContextMenu: ((GridCard) -> UIMenu?)?
    var onRefresh: (@MainActor () async -> Void)?
    var headerAccessory: ((String) -> HeaderAccessory?)?
    var topContent: TopContent?
    var bottomContent: BottomContent?
    var layoutPolicy: GridLayoutPolicy = .standard
    var prefetchPolicy: GridPrefetchPolicy = .standard
    var verticalPadding: CGFloat = 0
    var usesCanvasBackground = true

    func makeUIViewController(context: Context) -> CardGridViewController {
        let controller = CardGridViewController()
        configure(controller)
        return controller
    }

    func updateUIViewController(_ controller: CardGridViewController, context: Context) {
        configure(controller)
    }

    private func configure(_ controller: CardGridViewController) {
        controller.library = library
        controller.onSelect = onSelect
        controller.onContextMenu = onContextMenu
        controller.onRefresh = onRefresh
        if let headerAccessory {
            controller.configureHeaderAccessory = { sectionID, existing in
                guard let view = headerAccessory(sectionID) else {
                    return nil
                }
                if let host = existing as? UIHostingController<HeaderAccessory> {
                    host.rootView = view
                    return host
                }
                return UIHostingController(rootView: view)
            }
        } else {
            controller.configureHeaderAccessory = nil
        }
        if let topContent {
            controller.makeTopConfig = {
                UIHostingConfiguration {
                    topContent
                }
                .margins(.all, 0)
                .background(.clear)
            }
        } else {
            controller.makeTopConfig = nil
        }
        if let bottomContent {
            controller.makeBottomConfig = {
                UIHostingConfiguration {
                    bottomContent
                }
                .margins(.all, 0)
                .background(.clear)
            }
        } else {
            controller.makeBottomConfig = nil
        }
        controller.layoutPolicy = layoutPolicy
        controller.prefetchPolicy = prefetchPolicy
        controller.verticalPadding = verticalPadding
        controller.usesCanvasBackground = usesCanvasBackground
        controller.apply(sections: sections)
    }
}

extension CardGrid where TopContent == EmptyView, BottomContent == EmptyView, HeaderAccessory == EmptyView {
    init(
        sections: [GridSectionModel],
        library: LibraryModel,
        onSelect: @escaping (GridCard) -> Void,
        onContextMenu: ((GridCard) -> UIMenu?)? = nil,
        onRefresh: (@MainActor () async -> Void)? = nil,
        verticalPadding: CGFloat = 0,
        usesCanvasBackground: Bool = true
    ) {
        self.sections = sections
        self.library = library
        self.onSelect = onSelect
        self.onContextMenu = onContextMenu
        self.onRefresh = onRefresh
        self.headerAccessory = nil
        self.topContent = nil
        self.bottomContent = nil
        self.verticalPadding = verticalPadding
        self.usesCanvasBackground = usesCanvasBackground
    }
}

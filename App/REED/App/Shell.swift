import REEDCore
import REEDDesignSystem
import SwiftUI

struct AppShell: View {
    @Environment(WindowNavigation.self) private var navigation
    @Namespace private var zoom

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.tab) {
            Tab("Library", systemImage: "books.vertical", value: ShellTab.library) {
                RouteStack(path: $navigation.library) {
                    LibraryScreen()
                } destination: { route in
                    RouteScreen(route: route)
                }
            }
            Tab("Shelf", systemImage: "bookmark", value: ShellTab.shelf) {
                RouteStack(path: $navigation.shelf) {
                    ShelfScreen()
                } destination: { route in
                    RouteScreen(route: route)
                }
            }
        }
        .environment(\.zoomNamespace, zoom)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .libraryDialogs()
    }
}

struct RouteStack<Path: Hashable, Root: View, Destination: View>: View {
    @Binding var path: [Path]
    let root: Root
    let destination: (Path) -> Destination
    @State private var isInteractionLocked = false
    @State private var unlockTask: Task<Void, Never>?

    init(
        path: Binding<[Path]>,
        @ViewBuilder root: () -> Root,
        @ViewBuilder destination: @escaping (Path) -> Destination
    ) {
        _path = path
        self.root = root()
        self.destination = destination
    }

    var body: some View {
        NavigationStack(path: $path) {
            root
                .navigationDestination(for: Path.self) {
                    destination($0)
                }
        }
        .tint(REEDColor.accent)
        .environment(\.stackTop, path.last.map { AnyHashable($0) })
        .toolbarVisibility(path.isEmpty ? .automatic : .hidden, for: .tabBar)
        .allowsHitTesting(!isInteractionLocked)
        .onChange(of: path) {
            isInteractionLocked = true
            unlockTask?.cancel()
            unlockTask = Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else {
                    return
                }
                isInteractionLocked = false
            }
        }
    }
}

struct RouteScreen: View {
    let route: Route

    var body: some View {
        content
            .interactiveOnlyAtStackTop(route)
    }

    @ViewBuilder private var content: some View {
        switch route {
        case let .item(itemID, target):
            ItemScreen(itemID: itemID, target: target)
                .modifier(ZoomDestinationModifier(id: itemID))
        case let .album(albumName):
            AlbumScreen(name: albumName)
                .modifier(ZoomDestinationModifier(id: route))
        case let .source(sourceID):
            SourceScreen(id: sourceID)
                .modifier(ZoomDestinationModifier(id: route))
        case let .group(grouping, groupKey):
            GroupScreen(grouping: grouping, key: groupKey)
                .modifier(ZoomDestinationModifier(id: route))
        case .annotations:
            AnnotationsScreen()
        case .read:
            ReadScreen()
        }
    }
}

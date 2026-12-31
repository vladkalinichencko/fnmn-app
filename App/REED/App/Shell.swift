import REEDCore
import REEDDesignSystem
import SwiftUI

typealias LibraryItem = REEDCore.LibraryItem

enum ShellTab: Hashable {
    case library, shelf
}

enum Route: Hashable {
    case item(String, at: ReadingPosition? = nil)
    case album(String)
    case source(String)
    case group(LibraryGrouping, String)
    case annotations
    case read

    init(itemID: String, piece: Int?, seconds: Double?) {
        let target = seconds.map { ReadingPosition(blockID: itemID, videoSeconds: $0) }
            ?? piece.map(ReadingPosition.piece)
        self = .item(itemID, at: target)
    }

    init?(itemURL: URL) {
        guard itemURL.scheme == "reed", itemURL.host == "item",
              let query = URLComponents(url: itemURL, resolvingAgainstBaseURL: false)?.queryItems,
              let itemID = query.first(where: { $0.name == "id" })?.value,
              !itemID.isEmpty else {
            return nil
        }
        let piece = query.first { $0.name == "piece" }?.value.flatMap(Int.init)
        let seconds = query.first { $0.name == "seconds" }?.value.flatMap(Double.init)
        self.init(itemID: itemID, piece: piece, seconds: seconds)
    }
}

extension Annotation {
    var route: Route {
        Route(itemID: materialID, piece: piece, seconds: seconds)
    }
}

enum PendingRoute: Equatable {
    case none
    case continueReading

    func consume(_ phase: LibraryPhase, continued: () -> Route?) -> (PendingRoute, Route?) {
        guard self == .continueReading, phase == .ready else {
            return (self, nil)
        }
        return (.none, continued())
    }
}

@MainActor @Observable
final class WindowNavigation {
    var tab = ShellTab.library
    var library: [Route] = []
    var shelf: [Route] = []
    var pending = PendingRoute.none
    var pendingItems: [Route] = []

    var isAtRoot: Bool {
        (tab == .library ? library : shelf).isEmpty
    }

    func open(_ route: Route) {
        switch tab {
        case .library:
            library.append(route)
        case .shelf:
            shelf.append(route)
        }
    }

    func show(_ route: Route) {
        tab = .library
        library = [route]
    }

    func enqueue(_ route: Route, phase: LibraryPhase) {
        if phase == .ready {
            show(route)
        } else {
            pendingItems.append(route)
        }
    }

    func enqueueContinue(phase: LibraryPhase, continued: () -> Route?) {
        pending = .continueReading
        resolvePending(phase: phase, continued: continued)
    }

    func resolvePending(phase: LibraryPhase, continued: () -> Route?) {
        guard phase == .ready else {
            return
        }
        if !pendingItems.isEmpty {
            let queuedRoutes = pendingItems
            pendingItems = []
            pending = .none
            tab = .library
            library = queuedRoutes
            return
        }
        showPending(phase: phase, continued: continued)
    }

    func showPending(phase: LibraryPhase, continued: () -> Route?) {
        let wasContinue = pending == .continueReading
        let (rest, route) = pending.consume(phase, continued: continued)
        pending = rest
        if let route {
            show(route)
        } else if wasContinue, phase == .ready {
            tab = .library
            library = []
        }
    }
}

extension EnvironmentValues {
    @Entry var zoomNamespace: Namespace.ID?
    @Entry var stackTop: AnyHashable?
}

extension View {
    @ViewBuilder
    func zoomSource(of id: some Hashable & Sendable) -> some View {
        modifier(ZoomSourceModifier(id: id))
    }

    @ViewBuilder
    func zoomDestination(of id: some Hashable & Sendable) -> some View {
        modifier(ZoomDestinationModifier(id: id))
    }

    func interactiveOnlyAtStackTop(_ route: some Hashable) -> some View {
        modifier(StackTopInteraction(route: AnyHashable(route)))
    }
}

private struct StackTopInteraction: ViewModifier {
    let route: AnyHashable
    @Environment(\.stackTop) private var stackTop

    func body(content: Content) -> some View {
        content.allowsHitTesting(stackTop == route)
    }
}

private struct ZoomSourceModifier: ViewModifier {
    let id: AnyHashable
    @Environment(\.zoomNamespace) private var namespace

    init(id: some Hashable & Sendable) {
        self.id = AnyHashable(id)
    }

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
    }
}

private struct ZoomDestinationModifier: ViewModifier {
    let id: AnyHashable
    @Environment(\.zoomNamespace) private var namespace

    init(id: some Hashable & Sendable) {
        self.id = AnyHashable(id)
    }

    func body(content: Content) -> some View {
        if let namespace {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}

struct AppShell: View {
    @Environment(WindowNavigation.self) private var navigation
    @Namespace private var zoom

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.tab) {
            Tab("Library", systemImage: "books.vertical", value: ShellTab.library) {
                LibraryScreen()
            }
            Tab("Shelf", systemImage: "bookmark", value: ShellTab.shelf) {
                ShelfScreen()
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

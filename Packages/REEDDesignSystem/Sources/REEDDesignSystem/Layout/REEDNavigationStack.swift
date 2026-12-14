import SwiftUI

public struct REEDNavigationStack<Path: Hashable, Root: View, Destination: View>: View {
    @Binding public var path: [Path]
    private let root: Root
    private let destination: (Path) -> Destination

    public init(
        path: Binding<[Path]>,
        @ViewBuilder root: () -> Root,
        @ViewBuilder destination: @escaping (Path) -> Destination
    ) {
        self._path = path
        self.root = root()
        self.destination = destination
    }

    public var body: some View {
        NavigationStack(path: $path) {
            root
                .navigationDestination(for: Path.self) { route in
                    destination(route)
                }
        }
        .tint(REEDColor.accent)
    }
}

import SwiftUI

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

struct StackTopInteraction: ViewModifier {
    let route: AnyHashable
    @Environment(\.stackTop) private var stackTop

    func body(content: Content) -> some View {
        content.allowsHitTesting(stackTop == route)
    }
}

struct ZoomSourceModifier: ViewModifier {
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

struct ZoomDestinationModifier: ViewModifier {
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

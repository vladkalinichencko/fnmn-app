import REEDCore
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

enum NavigationCommand {
    case open(Route)
    case show(Route)
    case enqueue(Route, phase: LibraryPhase)
    case enqueueContinue(phase: LibraryPhase, continued: () -> Route?)
    case resolvePending(phase: LibraryPhase, continued: () -> Route?)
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

    func send(_ command: NavigationCommand) {
        switch command {
        case let .open(route):
            open(route)
        case let .show(route):
            show(route)
        case let .enqueue(route, phase):
            enqueue(route, phase: phase)
        case let .enqueueContinue(phase, continued):
            enqueueContinue(phase: phase, continued: continued)
        case let .resolvePending(phase, continued):
            resolvePending(phase: phase, continued: continued)
        }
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

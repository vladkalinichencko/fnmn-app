import REEDCore
import SwiftUI

enum ItemOpenTarget: Equatable {
    case screen(Route)
    case web(URL)
    case file(URL)
}

@MainActor
struct ItemOpener {
    let library: LibraryModel
    let imports: ImportJobs
    let navigation: WindowNavigation
    let openURL: OpenURLAction

    static func target(
        for item: LibraryItem,
        original: Original?,
        job: ImportJob?
    ) -> ItemOpenTarget {
        guard item.kind == .link || item.kind == .hub else {
            return .screen(.item(item.id))
        }
        if job?.primaryAction != nil {
            return .screen(.item(item.id))
        }
        switch original {
        case let .web(webURL)?:
            return .web(webURL)
        case let .file(fileURL)?:
            return .file(fileURL)
        case nil:
            return .screen(.item(item.id))
        }
    }

    func open(_ item: LibraryItem) {
        let destination = Self.target(
            for: item,
            original: library.original(of: item.id, page: item.originalURL),
            job: imports.job(of: item.id)
        )
        switch destination {
        case let .screen(route):
            navigation.open(route)
        case let .web(webURL):
            openURL(webURL)
        case let .file(fileURL):
            Task {
                await library.preview(fileURL)
            }
        }
    }
}

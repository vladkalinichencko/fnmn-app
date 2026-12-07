import REEDCore
import SwiftUI

struct SearchResults: View {
    let query: String
    var include: (@MainActor (SearchHit) -> Bool)?
    var groups: @MainActor ([SearchHit]) -> [(title: String, hits: [SearchHit])] = SearchHit.groupedBySource
    @Environment(LibraryModel.self) private var library
    @Environment(WindowNavigation.self) private var navigation
    @State private var state = SearchScreenState.idle

    var body: some View {
        let filteredHits = state.all.filter { searchHit in
            include?(searchHit) ?? true
        }
        let groupedSections = groups(filteredHits)

        SearchResultsList(
            query: query,
            searching: state.isSearching,
            empty: groupedSections.allSatisfy(\.hits.isEmpty)
        ) {
            ForEach(Array(groupedSections.enumerated()), id: \.offset) { _, resultSection in
                Section(resultSection.title) {
                    ForEach(resultSection.hits) { searchHit in
                        Button {
                            navigation.open(searchHit.route)
                        } label: {
                            ResultRow(
                                title: library.queries.item(searchHit.itemID)?.title ?? searchHit.itemID,
                                excerpt: searchHit.text,
                                spans: [searchHit.span].compactMap(\.self),
                                seconds: searchHit.seconds
                            )
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                }
            }
        }
        .task(id: query) {
            await search()
        }
    }

    private func search() async {
        let activeQuery = query
        guard activeQuery.contains(where: { !$0.isWhitespace }) else {
            state = .idle
            return
        }

        state = .searching(activeQuery, [])
        let searchHits = await library.search(activeQuery) { incomingHits in
            guard !Task.isCancelled else {
                return
            }
            state.absorb(incomingHits, needle: activeQuery)
        }

        guard !Task.isCancelled else {
            return
        }
        state = .ready(searchHits)
    }
}

extension SearchHit {
    var route: Route {
        switch source {
        case .transcript:
            .item(itemID, seconds: seconds)
        case .material, .text, .annotation:
            .item(itemID, piece: piece)
        }
    }
}

enum SearchScreenState: Equatable {
    case idle
    case searching(String, [SearchHit])
    case ready([SearchHit])

    var all: [SearchHit] {
        switch self {
        case .idle:
            []
        case let .searching(_, searchHits), let .ready(searchHits):
            searchHits
        }
    }

    var isSearching: Bool {
        if case .searching = self {
            return true
        }
        return false
    }

    mutating func absorb(_ newHits: [SearchHit], needle: String) {
        guard case let .searching(activeQuery, accumulatedHits) = self,
              activeQuery == needle else {
            return
        }
        self = .searching(activeQuery, accumulatedHits + newHits)
    }
}

struct ResultRow: View {
    let title: String
    var subtitle: String?
    var excerpt: String?
    var spans: [TextSpan] = []
    var seconds: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.headline)
                    .lineLimit(2)
                if let subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let seconds {
                    Text(Self.time(seconds))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if let excerpt, !excerpt.isEmpty {
                Text(AttributedString.highlighted(excerpt, spans: spans))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    static func time(_ seconds: Double) -> String {
        let totalSeconds = Int(seconds.rounded())
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }
}

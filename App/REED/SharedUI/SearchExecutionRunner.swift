import Foundation
import REEDCore

enum SearchExecutionRunner {
    @MainActor
    static func run(
        query: String,
        sort: GroupSort,
        library: LibraryModel,
        include: (@MainActor (SearchHit) -> Bool)?,
        onProgress: @escaping @MainActor (SearchScreenState, [SearchCollectionGroup]) -> Void
    ) async {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            onProgress(.idle, [])
            return
        }
        var currentState = SearchScreenState.searching(query, [])
        var currentGroups: [SearchCollectionGroup] = []
        onProgress(currentState, currentGroups)

        try? await Task.sleep(for: .milliseconds(160))
        guard !Task.isCancelled else {
            return
        }

        let searchHits = await library.search(query) { incomingHits in
            guard !Task.isCancelled else {
                return
            }
            let filteredHits = incomingHits.filter { searchHit in
                include?(searchHit) ?? true
            }
            currentState.absorb(incomingHits, needle: query)
            if !filteredHits.isEmpty {
                currentGroups = SearchCollectionGroup.appending(
                    filteredHits,
                    to: currentGroups,
                    query: query,
                    titleOf: { itemID in
                        library.queries.item(itemID)?.title ?? itemID
                    },
                    collectionsOf: { itemID in
                        let albums = library.snapshot.albums(of: itemID)
                        return albums.isEmpty ? ["Unsorted"] : albums
                    }
                )
            }
            onProgress(currentState, currentGroups)
        }

        guard !Task.isCancelled else {
            return
        }
        let finalState = SearchScreenState.ready(query, searchHits)
        if sort != .standard || (currentGroups.isEmpty && !searchHits.isEmpty) {
            let filteredHits = searchHits.filter { searchHit in
                include?(searchHit) ?? true
            }
            currentGroups = SearchCollectionGroup.grouped(
                filteredHits,
                query: query,
                sort: sort,
                titleOf: { itemID in
                    library.queries.item(itemID)?.title ?? itemID
                },
                collectionsOf: { itemID in
                    let albums = library.snapshot.albums(of: itemID)
                    return albums.isEmpty ? ["Unsorted"] : albums
                },
                addedAtOf: { itemID in
                    library.snapshot.addedAt[itemID]
                },
                openedAtOf: { itemID in
                    library.progress.readings[itemID]?.openedAt
                }
            )
        }
        onProgress(finalState, currentGroups)
    }
}

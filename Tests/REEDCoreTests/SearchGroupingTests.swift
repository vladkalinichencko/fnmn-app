import REEDCore
import XCTest

final class SearchGroupingTests: XCTestCase {
    func testSearchGroupingFollowsActiveCollectionOrderAndKeepsUnsortedLast() {
        var snapshot = LibrarySnapshot()
        snapshot.albums = ["Design", "AI"]
        let hits = [
            SearchHit(itemID: "u1", source: .material, text: "Unsorted match"),
            SearchHit(itemID: "a1", source: .text, piece: 2, text: "AI match"),
            SearchHit(itemID: "d1", source: .material, text: "Design and AI match")
        ]
        snapshot.placements = [
            "a1": ["AI"],
            "d1": ["Design", "AI"],
            "u1": []
        ]

        let sections = LibraryQueries(snapshot).searchSections(
            for: hits,
            by: .albums,
            sortedBy: .standard,
            progress: ReadingProgress()
        )

        XCTAssertEqual(sections.map(\.title), ["Design", "AI", "Unsorted"])
        XCTAssertEqual(sections[0].hits.map(\.itemID), ["d1"])
        XCTAssertEqual(sections[1].hits.map(\.itemID), ["a1", "d1"])
        XCTAssertEqual(sections[2].hits.map(\.itemID), ["u1"])
    }

    func testSearchGroupingSupportsTypesAndAuthors() {
        let article = Material(
            id: "a1",
            kind: .article,
            title: "Essay",
            sourceURL: nil,
            byline: "Ada"
        )
        let video = Material(
            id: "v1",
            kind: .video,
            title: "Talk",
            sourceURL: nil
        )
        var snapshot = LibrarySnapshot()
        snapshot.articles = [article, video].map { ArticleEntry(ImportPackage(material: $0, sections: [], blocks: [])) }
        snapshot.albums = ["Talks", "Library"]
        snapshot.placements = ["a1": ["Library"], "v1": ["Talks", "Library"]]
        snapshot.addedAt = ["v1": .now]
        let queries = LibraryQueries(snapshot)
        let hits = [
            SearchHit(itemID: "v1", source: .transcript, seconds: 12, text: "Hello"),
            SearchHit(itemID: "a1", source: .material, text: "Essay")
        ]

        for grouping in LibraryGrouping.allCases {
            for sort in GroupSort.allCases {
                let sections = queries.searchSections(
                    for: hits,
                    by: grouping,
                    sortedBy: sort,
                    progress: ReadingProgress()
                )
                let groups = queries.groups(by: grouping, sortedBy: sort)
                XCTAssertEqual(sections.prefix(groups.count).map(\.title), groups.map(\.name))
                for (section, group) in zip(sections, groups) {
                    let items = queries.items(in: grouping, key: group.key)
                    XCTAssertEqual(Set(section.hits.map(\.itemID)), Set(items.map(\.id)))
                }
            }
        }

        let byAuthor = queries.searchSections(
            for: hits,
            by: .authors,
            sortedBy: .standard,
            progress: ReadingProgress()
        )
        XCTAssertEqual(byAuthor.map(\.title), ["Ada", "Other"])
        XCTAssertEqual(byAuthor[0].hits.map(\.itemID), ["a1"])
        XCTAssertEqual(byAuthor[1].hits.map(\.itemID), ["v1"])
    }
}

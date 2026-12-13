@testable import REEDCore
import Foundation
import Testing

@Suite struct GroupingTests {
    private func package(_ id: String, kind: Material.Kind = .article, source: String?, title: String) -> ImportPackage {
        ImportPackage(
            material: Material(
                id: id,
                kind: kind,
                title: title,
                sourceURL: source.map { URL(string: "https://\($0).example/\(id)")! },
                byline: nil
            ),
            sections: [],
            blocks: [],
            body: "A paragraph long enough to be an excerpt for the tile."
        )
    }

    @Test func aMaterialWithoutASourceOrBylineIsInNoAuthorGroup() throws {
        var library = LibrarySnapshot()
        try library.importPackage(package("a", source: "alpha", title: "A"), at: Date(timeIntervalSince1970: 1_000))
        try library.importPackage(package("b", kind: .book, source: nil, title: "B"), at: Date(timeIntervalSince1970: 2_000))
        let queries = LibraryQueries(library)
        #expect(queries.groups(by: .authors, sortedBy: .standard).map(\.name) == ["alpha"])
        #expect(queries.items.count == 2)
    }

    @Test func anUndatedMaterialFallsIntoEarlierAndSortsLast() throws {
        var library = LibrarySnapshot()
        try library.importPackage(package("dated", source: "alpha", title: "Dated"), at: Date(timeIntervalSince1970: 1_000_000_000))
        let undated = ArticleEntry(package("undated", source: "alpha", title: "Undated"))
        library.articles.append(undated)
        let queries = LibraryQueries(library)
        let months = queries.groups(by: .months, sortedBy: .standard)
        #expect(months.map(\.key) == ["2001-09", "0000"])
        #expect(months.last?.name == "Earlier")
        let arranged = LibraryQueries.arrange(queries.items, sortedBy: .title, groupedBy: .months)
        #expect(arranged.map(\.id) == ["2001-09", "0000"])
        #expect(arranged.last?.title == "Earlier")
    }

    @Test func arrangingByAuthorPutsAnUnattributedItemUnderOther() throws {
        var library = LibrarySnapshot()
        try library.importPackage(package("a", source: "alpha", title: "A"), at: Date(timeIntervalSince1970: 1_000))
        try library.importPackage(package("b", kind: .book, source: nil, title: "B"), at: Date(timeIntervalSince1970: 2_000))
        let queries = LibraryQueries(library)
        let sections = LibraryQueries.arrange(queries.items, sortedBy: .title, groupedBy: .authors)
        #expect(sections.map(\.title) == ["alpha", "Other"])
        #expect(sections.last?.items.map(\.id) == ["b"])
    }

    @Test func arrangingWithNoGroupingIsOneSection() throws {
        var library = LibrarySnapshot()
        try library.importPackage(package("b", source: "alpha", title: "B"), at: Date(timeIntervalSince1970: 1_000))
        try library.importPackage(package("a", source: "alpha", title: "A"), at: Date(timeIntervalSince1970: 2_000))
        let sections = LibraryQueries.arrange(LibraryQueries(library).items, sortedBy: .title, groupedBy: .none)
        #expect(sections.count == 1)
        #expect(sections.first?.id == "all")
        #expect(sections.first?.title == nil)
        #expect(sections.first?.items.map(\.id) == ["a", "b"])
    }
}

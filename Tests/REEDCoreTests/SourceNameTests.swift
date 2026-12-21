@testable import REEDCore
import Foundation
import Testing

@Suite struct SourceNameTests {
    private func package(source: PageSource?) -> ImportPackage {
        ImportPackage(
            material: Material(
                id: "article:source",
                kind: .article,
                title: "A post",
                sourceURL: URL(string: "https://blog.example.com/post")!,
                byline: nil,
                source: source
            ),
            sections: [],
            blocks: [],
            body: "A paragraph long enough to be an excerpt for the tile."
        )
    }

    @Test func theServersPublisherWinsOverTheHostGuess() throws {
        var library = LibrarySnapshot()
        let declared = PageSource(name: "The Blog", homepage: URL(string: "https://blog.example.com")!)
        try library.importPackage(package(source: declared), at: Date(timeIntervalSince1970: 1_000))
        let queries = LibraryQueries(library)
        #expect(queries.item("article:source")?.source?.name == "The Blog")
        #expect(queries.groups(by: .authors, sortedBy: .name).map(\.name) == ["The Blog"])
    }

    @Test func aDeclaredSourceWithoutANameUsesItsHost() throws {
        var library = LibrarySnapshot()
        let declared = PageSource(name: nil, homepage: URL(string: "https://blog.example.com")!)
        try library.importPackage(package(source: declared), at: Date(timeIntervalSince1970: 1_000))
        #expect(LibraryQueries(library).item("article:source")?.source?.name == "example")
    }

    @Test func aPageTheServerDidNotNameFallsBackToItsHost() throws {
        var library = LibrarySnapshot()
        try library.importPackage(package(source: nil), at: Date(timeIntervalSince1970: 1_000))
        #expect(LibraryQueries(library).item("article:source")?.source?.name == "example")
    }

    @Test func queriesSourcesIncludesAllRealSourcesSortedByCountThenName() throws {
        var library = LibrarySnapshot()
        let date = Date(timeIntervalSince1970: 1_000)
        let alpha = PageSource(name: "Alpha Blog", homepage: URL(string: "https://alpha.example.com")!)
        let beta = PageSource(name: "Beta Journal", homepage: URL(string: "https://beta.example.com")!)
        let gamma = PageSource(name: "Gamma Notes", homepage: URL(string: "https://gamma.example.com")!)

        for (index, source) in [beta, beta, alpha, gamma].enumerated() {
            let pkg = ImportPackage(
                material: Material(
                    id: "article:\(index)",
                    kind: index == 3 ? .video : .article,
                    title: "Post \(index)",
                    sourceURL: URL(string: "https://site\(index).example.com/p")!,
                    byline: nil,
                    source: source
                ),
                sections: [],
                blocks: [],
                body: "Body text for source indexing."
            )
            try library.importPackage(pkg, at: date)
        }
        let hub = ImportPackage(
            material: Material(
                id: "hub:only",
                kind: .hub,
                title: "Manual Hub",
                sourceURL: URL(string: "https://hub.example.com")!,
                byline: nil,
                source: nil
            ),
            sections: [],
            blocks: [],
            body: ""
        )
        try library.importPackage(hub, at: date)

        let queries = LibraryQueries(library)
        #expect(queries.sources.map(\.name) == ["Beta Journal", "Alpha Blog", "example", "Gamma Notes"])
        #expect(queries.sources.map(\.count) == [2, 1, 1, 1])
        for summary in queries.sources {
            #expect(queries.items(fromSource: summary.id).count == summary.count)
        }
    }
}

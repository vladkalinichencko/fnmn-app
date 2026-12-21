@testable import REEDCore
import Foundation
import Testing

struct CollectedCatalogSpeedTests {
    private static let library: LibrarySnapshot = {
        var library = LibrarySnapshot()
        let body = (1 ... 40).map { index in
            index % 8 == 1 ? "## Section \(index)" : "Paragraph \(index) explains the idea with a [link](https://example.com/\(index))."
        }.joined(separator: "\n\n")
        for index in 0 ..< 1500 {
            let package = ImportPackage(
                material: Material(id: "article:\(index)", kind: .article, title: "Article \(index) on kernels", sourceURL: URL(string: "https://site\(index % 90).example.com/post/\(index)")),
                sections: [], blocks: [], folders: ["Album \(index % 12)"], body: body,
                serverJobID: "job:\(index)"
            )
            try! library.importPackage(package, at: Date(timeIntervalSinceReferenceDate: Double(index)))
        }
        return library
    }()

    @Test func repeatedLookupsAfterANoteEditFitTheFrameBudget() throws {
        let initial = LibraryQueries(Self.library)
        let target = AnnotationTarget(materialID: "article:0", piece: 0, text: "quote")
        let edited = try Self.library.applying(.note("note", target))
        let start = ContinuousClock.now
        let queries = initial.updatingAnnotations(from: edited)
        let edit = ContinuousClock.now - start
        let sample = Array(queries.items.prefix(100))
        let source = try #require(sample.first?.source?.id)
        var hits = 0
        let entries = ContinuousClock().measure {
            for item in sample where queries.entry(item.id) != nil {
                hits += 1
            }
        }
        let deliveries = ContinuousClock().measure {
            for index in sample.indices where queries.storedJobIDs.contains("job:\(index)") {
                hits += 1
            }
        }
        let sources = ContinuousClock().measure {
            for _ in sample where !queries.items(fromSource: source).isEmpty {
                hits += 1
            }
        }
        #expect(hits == sample.count * 3)
        let sorted = bestTime {
            _ = LibraryQueries.arrange(queries.items, sortedBy: .newest, groupedBy: .none)
        }
        let grouped = bestTime {
            _ = queries.groups(by: .types, sortedBy: .standard)
        }
        for elapsed in [entries, deliveries, sources, edit, sorted, grouped] {
            #expect(elapsed < .milliseconds(5))
        }
    }

    @Test func albumSummariesOverCollectedMaterialsFitTheFrameBudget() {
        let queries = LibraryQueries(Self.library)
        let elapsed = bestTime {
            _ = queries.albumSummaries
        }
        #expect(elapsed < .milliseconds(5))
    }

    private func bestTime(_ operation: () -> Void) -> Duration {
        var best = ContinuousClock().measure(operation)
        for _ in 1 ..< 10 {
            best = min(best, ContinuousClock().measure(operation))
        }
        return best
    }
}

import CryptoKit
import Foundation
import Testing
@testable import REEDCore

private func searchBody(_ paragraphs: [String], id: String) -> SearchBody {
    let package = ImportPackage(
        material: Material(id: id, kind: .article, title: "Paper", sourceURL: URL(string: "https://x.org/a")),
        sections: [],
        blocks: [],
        body: paragraphs.joined(separator: "\n\n")
    )
    return SearchBody(package)
}

private func articleEntry(_ title: String, id: String) -> ArticleEntry {
    ArticleEntry(ImportPackage(
        material: Material(id: id, kind: .article, title: title, sourceURL: URL(string: "https://x.org/a")),
        sections: [],
        blocks: [],
        body: ""
    ))
}

private let identity: @Sendable (String) -> String = { $0 }

struct SearchIndexTests {
    @Test func hitsComeFromEverySourceInTheSourcesOrder() async {
        let bodies = ["article:one": searchBody(["A paragraph about entropy."], id: "article:one")]
        let index = await SearchIndex.load(bodies: bodies, plainText: identity)
        let annotation = Annotation(materialID: "article:one", piece: 0, text: "Entropy", note: "")
        let hits = await index.hits(
            query: "entropy",
            articles: [articleEntry("Entropy in kernels", id: "article:one")],
            annotations: [annotation],
            addedAt: [:]
        )
        #expect(hits.map(\.source) == [.material, .text, .annotation])
    }

    @Test func yieldsOneArticleAtATimeMergingMaterialWithBodyAndAnnotations() async {
        let bodies = [
            "article:body": searchBody(["A paragraph about entropy."], id: "article:body"),
        ]
        let index = await SearchIndex.load(bodies: bodies, plainText: identity)
        let articles = [
            articleEntry("Entropy title only", id: "article:title"),
            articleEntry("Entropy in text", id: "article:body"),
        ]
        let annotations = [
            Annotation(materialID: "article:body", piece: 0, text: "Entropy", note: ""),
        ]
        var batches: [[SearchHit]] = []
        _ = await index.hits(
            query: "entropy",
            articles: articles,
            annotations: annotations,
            addedAt: [:]
        ) { batch in
            batches.append(batch)
        }

        #expect(batches.count == 3)
        #expect(batches.allSatisfy { Set($0.map(\.itemID)).count == 1 })
        #expect(batches[0].map(\.itemID) == ["article:body", "article:body"])
        #expect(Set(batches[0].map(\.source)) == Set([.material, .text]))
        #expect(batches[1].map(\.source) == [.annotation])
        #expect(batches[2].map(\.itemID) == ["article:title"])
        #expect(batches[2].map(\.source) == [.material])
    }

    @Test func aTextHitSpansTheWordsTheReaderSees() async {
        let bodies = ["article:one": searchBody(["Some **bold** entropy here."], id: "article:one")]
        let index = await SearchIndex.load(bodies: bodies) { $0.replacingOccurrences(of: "**", with: "") }
        let hits = await index.hits(query: "entropy", articles: [], annotations: [], addedAt: [:])
        let hit = hits.first
        #expect(hit?.source == .text)
        #expect(hit?.piece == 0)
        let plain = "Some bold entropy here."
        let span = hit?.span
        #expect(span.map { (plain as NSString).substring(with: NSRange(location: $0.start, length: $0.length)) } == "entropy")
    }

    @Test func matchingIgnoresCaseAndDiacritics() async {
        let bodies = ["article:one": searchBody(["Café society."], id: "article:one")]
        let index = await SearchIndex.load(bodies: bodies, plainText: identity)
        let hits = await index.hits(query: "CAFE", articles: [], annotations: [], addedAt: [:])
        #expect(hits.count == 1)
    }

    @Test func fastPlainTextStripsLatexAndMarkdownWithoutBreakingSpans() async {
        let raw = "For $i = 1, \\dots, M$ do $h_i(0) \\leftarrow +1$ with $p(b_i^{(\\text{h})})$ and **bold** Hi!"
        let cleaned = SearchIndex.fastPlainText(raw)
        #expect(!cleaned.contains("$"))
        #expect(!cleaned.contains("\\leftarrow"))
        #expect(!cleaned.contains("\\text"))
        #expect(!cleaned.contains("{"))
        #expect(!cleaned.contains("**"))
        #expect(cleaned.contains("bold"))
        #expect(cleaned.contains("Hi!"))
        #expect(cleaned.contains("h"))

        let bodies = ["article:math": searchBody([raw], id: "article:math")]
        let index = await SearchIndex.load(bodies: bodies, plainText: SearchIndex.fastPlainText)
        let hits = await index.hits(query: "bold", articles: [], annotations: [], addedAt: [:])
        let hit = hits.first
        let span = hit?.span
        #expect(span.map { (cleaned as NSString).substring(with: NSRange(location: $0.start, length: $0.length)) } == "bold")
    }

    @Test func aTranscriptHitKeepsItsSeconds() async throws {
        let package = ImportPackage(
            material: Material(id: "video:one", kind: .video, title: "Talk", sourceURL: URL(string: "https://youtu.be/x")),
            sections: [],
            blocks: [Block(id: "t1", sectionID: nil, kind: .transcript, html: "The entropy rises.", startSeconds: 42)]
        )
        let index = await SearchIndex.load(bodies: ["video:one": SearchBody(package)], plainText: identity)
        let target = AnnotationTarget(
            materialID: package.material.id,
            piece: 0,
            text: "The entropy rises.",
            seconds: 42
        )
        let saved = try LibrarySnapshot().applying(.note("Entropy example", target))
        let data = try JSONEncoder().encode(saved.annotations)
        let notes = try JSONDecoder().decode([Annotation].self, from: data)
        let hits = await index.hits(query: "entropy", articles: [], annotations: notes, addedAt: [:])
        #expect(notes.first?.seconds == 42)
        #expect(hits.map(\.source).contains(.transcript))
        #expect(hits.map(\.source).contains(.annotation))
        #expect(hits.allSatisfy { $0.seconds == 42 })
    }

    @Test func newerMaterialsComeFirstInsideOneSource() async {
        let bodies = [
            "article:old": searchBody(["An entropy of ideas."], id: "article:old"),
            "article:new": searchBody(["An entropy of words."], id: "article:new"),
        ]
        let index = await SearchIndex.load(bodies: bodies, plainText: identity)
        let hits = await index.hits(
            query: "entropy",
            articles: [],
            annotations: [],
            addedAt: ["article:old": Date(timeIntervalSinceReferenceDate: 1), "article:new": Date(timeIntervalSinceReferenceDate: 2)]
        )
        #expect(hits.map(\.itemID) == ["article:new", "article:old"])
    }

    @Test func matchingKeepsWhitespaceExactly() async {
        let bodies = ["article:one": searchBody(["A quick  brown\nfox."], id: "article:one")]
        let index = await SearchIndex.load(bodies: bodies, plainText: identity)
        let exact = await index.hits(query: "quick  brown\nfox", articles: [], annotations: [], addedAt: [:])
        #expect(exact.count == 1)
        let collapsed = await index.hits(query: "quick brown fox", articles: [], annotations: [], addedAt: [:])
        #expect(collapsed.isEmpty)
        let trailing = await index.hits(query: "fox. ", articles: [], annotations: [], addedAt: [:])
        #expect(trailing.isEmpty)
    }

    @Test func markupNeverReachesTheFoldedText() async {
        let bodies = ["article:one": searchBody(["Visible entropy.", "```swift\nhiddenToken()\n```"], id: "article:one")]
        let index = await SearchIndex.load(bodies: bodies) { $0.replacingOccurrences(of: "hiddenToken()", with: "") }
        let markup = await index.hits(query: "hiddentoken", articles: [], annotations: [], addedAt: [:])
        #expect(markup.isEmpty)
        let visible = await index.hits(query: "entropy", articles: [], annotations: [], addedAt: [:])
        #expect(visible.count == 1)
    }

    @Test func anEmptyQueryFindsNothing() async {
        let index = await SearchIndex.load(bodies: [:], plainText: identity)
        let hits = await index.hits(query: "   ", articles: [articleEntry("Entropy", id: "article:one")], annotations: [], addedAt: [:])
        #expect(hits.isEmpty)
    }

    @Test func theIndexBuildsOffTheMainThread() async {
        let bodies = ["article:one": searchBody(["An entropy of ideas."], id: "article:one")]
        let index = await SearchIndex.load(bodies: bodies) { text in
            Thread.isMainThread ? "main" : text
        }
        let hits = await index.hits(query: "entropy", articles: [], annotations: [], addedAt: [:])
        #expect(hits.count == 1)
    }

    @Test func theComputationRunsOffTheMainThread() async {
        let bodies = ["article:one": searchBody(["An entropy of ideas."], id: "article:one")]
        let index = await SearchIndex.load(bodies: bodies) { text in
            Thread.isMainThread ? "main" : text
        }
        let offMain = await index.hits(query: "entropy", articles: [], annotations: [], addedAt: [:])
        #expect(offMain.count == 1)
    }

    @Test func hitsStreamAsTheyAreFound() async {
        let bodies = [
            "article:one": searchBody(["An entropy of ideas."], id: "article:one"),
            "article:two": searchBody(["An entropy of words."], id: "article:two"),
        ]
        let index = await SearchIndex.load(bodies: bodies, plainText: identity)
        var yields: [[SearchHit]] = []
        let found = await index.hits(
            query: "entropy",
            articles: [articleEntry("Entropy in kernels", id: "article:one")],
            annotations: [],
            addedAt: [:]
        ) { yields.append($0) }
        #expect(yields.count >= 2)
        #expect(yields.allSatisfy { Set($0.map(\.itemID)).count == 1 })
        #expect(yields.first?.contains(where: { $0.source == .text }) == true)
        #expect(Set(yields.flatMap(\.self).map(\.id)) == Set(found.map(\.id)))
    }

    @Test func hitsOverCollectedBodiesFitTheFrameBudget() async {
        let bodies = Dictionary(uniqueKeysWithValues: (0 ..< 1500).map { index in
            ("article:\(index)", searchBody((1 ... 40).map { $0 == 20 ? "Paragraph \($0) about entropy." : "Paragraph \($0) about kernels." }, id: "article:\(index)"))
        })
        let index = await SearchIndex.load(bodies: bodies, plainText: identity)
        var best = Double.infinity
        for _ in 0 ..< 10 {
            let start = ContinuousClock.now
            _ = await index.hits(query: "entropy", articles: [], annotations: [], addedAt: [:])
            best = min(best, Double((ContinuousClock.now - start) / .milliseconds(1)))
        }
        #expect(best < 120, "hits over the collected bodies took \(best) ms at best")
    }

    @Test func materialAndFuzzyHitsReturnMatchedWordSpans() async {
        let bylinePackage = ImportPackage(
            material: Material(
                id: "article:byline",
                kind: .article,
                title: "Plain title",
                sourceURL: URL(string: "https://x.org/a"),
                byline: "Diffusion Lab"
            ),
            sections: [],
            blocks: [],
            body: ""
        )
        let entry = ArticleEntry(bylinePackage)
        let index = await SearchIndex.load(bodies: [:], plainText: identity)
        let exactHits = await index.hits(query: "diffusion", articles: [entry], annotations: [], addedAt: [:])
        #expect(exactHits.first?.span != nil)

        let fuzzyHits = await index.hits(query: "difusion", articles: [entry], annotations: [], addedAt: [:])
        #expect(fuzzyHits.first?.span != nil)

        let fuzzySpans = ReadingSearch.fuzzySpans(query: "difusion", in: "Entropy drives diffusion models.")
        #expect(fuzzySpans.count == 1)
        let matched = fuzzySpans[0].range(in: "Entropy drives diffusion models.").map { String("Entropy drives diffusion models."[$0]) }
        #expect(matched == "diffusion")
    }

    @Test func openExistingReusesManifestIndexedDatabaseWithoutRebuilding() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "reed-search-open-existing-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: folder)
        }
        let storageURL = folder.appending(path: "index.sqlite")

        let missing = await SearchIndex.openExisting(storageURL: storageURL, expectedManifestSignature: "manifest-1")
        #expect(missing == nil)
        #expect(!FileManager.default.fileExists(atPath: storageURL.path))

        let bodies = ["article:one": searchBody(["A paragraph about entropy."], id: "article:one")]
        _ = await SearchIndex.load(
            bodies: bodies,
            plainText: SearchIndex.fastPlainText,
            storageURL: storageURL,
            manifestSignature: "manifest-1",
            incomplete: true
        )

        let fresh = await SearchIndex.openExisting(storageURL: storageURL, expectedManifestSignature: "manifest-1")
        #expect(fresh?.isUpToDate == true)
        #expect(fresh?.incomplete == true)
        let freshHits = await fresh?.index.hits(query: "entropy", articles: [], annotations: [], addedAt: [:]) ?? []
        #expect(freshHits.count == 1)

        let stale = await SearchIndex.openExisting(storageURL: storageURL, expectedManifestSignature: "manifest-2")
        #expect(stale?.isUpToDate == false)
        let staleHits = await stale?.index.hits(query: "entropy", articles: [], annotations: [], addedAt: [:]) ?? []
        #expect(staleHits.count == 1)
    }

    @Test func fastPlainTextCollapsesMultilineLatexSpacingAndPunctuation() {
        let raw = "Equation\n\n$$z_i(x \\; , (t+1)) = \\sum_{j=1}^{n} \\left( H_{ij} \\; \\right) \\dots$$\n\nwith bold Hi!"
        let cleaned = SearchIndex.fastPlainText(raw)
        #expect(!cleaned.contains("\n"))
        #expect(!cleaned.contains("\\;"))
        #expect(!cleaned.contains("  "))
        #expect(!cleaned.contains(" ,"))
        #expect(!cleaned.contains(" ;"))
        #expect(!cleaned.contains("( "))
        #expect(!cleaned.contains(" )"))
        #expect(cleaned.contains("…"))
        #expect(cleaned.contains("Hi!"))
    }

    @Test func searchExcerptCollapsesMultilineWhitespaceWhilePreservingSpan() {
        let raw = "Intro line\n\n   with   entropy   here."
        let nsRaw = raw as NSString
        let range = nsRaw.range(of: "entropy")
        let excerpt = SearchExcerpt.around(raw, span: TextSpan(start: range.location, length: range.length))
        #expect(!excerpt.text.contains("\n"))
        #expect(!excerpt.text.contains("  "))
        let sliced = (excerpt.text as NSString).substring(with: NSRange(location: excerpt.span.start, length: excerpt.span.length))
        #expect(sliced == "entropy")
    }

    @Test func streamQueryDoesNotDuplicateMaterialHitsAcrossMultipleChunks() async {
        let paragraphs = (0 ..< 40).map { "Paragraph \($0) about entropy." }
        let bodies = ["article:big": searchBody(paragraphs, id: "article:big")]
        let index = await SearchIndex.load(bodies: bodies, plainText: identity)
        var batches: [[SearchHit]] = []
        _ = await index.hits(
            query: "entropy",
            articles: [articleEntry("Entropy book", id: "article:big")],
            annotations: [],
            addedAt: [:]
        ) { batch in
            batches.append(batch)
        }
        #expect(batches.count >= 2)
        let materialHits = batches.flatMap(\.self).filter { $0.source == .material }
        #expect(materialHits.count == 1)
    }

    @Test func bodyHitsMatchesWithoutSQLiteIndex() {
        let package = ImportPackage(
            material: Material(id: "article:cold", kind: .article, title: "Cold", sourceURL: URL(string: "https://x.org/a")),
            sections: [],
            blocks: [Block(id: "t1", sectionID: nil, kind: .transcript, html: "Entropy rising.", startSeconds: 12)],
            body: "A paragraph\n\nabout entropy."
        )
        let body = SearchBody(package)
        let hits = SearchIndex.bodyHits(in: body, query: "entropy", plainText: SearchIndex.fastPlainText)
        #expect(hits.map(\.source) == [.text, .transcript])
        #expect(hits[1].seconds == 12)
        let textHit = hits[0]
        let span = textHit.span
        #expect(span.map { (textHit.text as NSString).substring(with: NSRange(location: $0.start, length: $0.length)) } == "entropy")
    }

    @Test func folderNameMatchesLowercaseSHA256HexAcrossInputs() {
        let samples = ["", "article:https://example.com/a", "café:über-∑", String(repeating: "x", count: 512)]
        for sample in samples {
            let expected = SHA256.hash(data: Data(sample.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
            #expect(PerArticleStateStore.folderName(for: sample) == expected)
            #expect(PerArticleStateStore.folderName(for: sample).count == 64)
        }
    }
}

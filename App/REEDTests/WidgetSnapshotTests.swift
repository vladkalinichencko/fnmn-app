import os
import REEDCore
import XCTest
@testable import REED

final class WidgetSnapshotTests: XCTestCase {
    private final class SpyWidgetIO: WidgetSnapshotIO, @unchecked Sendable {
        struct State {
            var snapshot: WidgetSnapshot?
            var covers = Set<String>()
            var writeCount = 0
            var copyCount = 0
            var reloadCount = 0
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var counts: (writes: Int, copies: Int, reloads: Int) {
            state.withLock { current in
                (current.writeCount, current.copyCount, current.reloadCount)
            }
        }

        func readSnapshot() -> WidgetSnapshot? {
            state.withLock { $0.snapshot }
        }

        func writeSnapshot(_ snapshot: WidgetSnapshot) {
            XCTAssertFalse(Thread.isMainThread)
            state.withLock { current in
                current.snapshot = snapshot
                current.writeCount += 1
            }
        }

        func hasCover(named name: String) -> Bool {
            state.withLock { $0.covers.contains(name) }
        }

        func storeCover(from source: URL, as name: String) {
            XCTAssertFalse(Thread.isMainThread)
            state.withLock { current in
                current.covers.insert(name)
                current.copyCount += 1
            }
        }

        func pruneCovers(keeping names: Set<String>) {
            state.withLock { current in
                current.covers = current.covers.intersection(names)
            }
        }

        func reloadTimelines() {
            state.withLock { current in
                current.reloadCount += 1
            }
        }
    }

    private func item(_ id: String, piece: Int?) -> WidgetItem {
        WidgetItem(id: id, title: id, source: "Source", progress: 0.4, piece: piece, cover: nil, kind: "article")
    }

    func testTheSpareStandsForHalfADayAndThenAnotherTakesItsPlace() {
        let snapshot = WidgetSnapshot(items: [], spares: [item("a", piece: 1), item("b", piece: 2), item("c", piece: 3)])
        let morning = Date(timeIntervalSince1970: 0)
        let later = morning.addingTimeInterval(3_600)
        let tomorrow = morning.addingTimeInterval(43_200 * 2)

        XCTAssertEqual(snapshot.spare(at: morning)?.id, snapshot.spare(at: later)?.id)
        XCTAssertEqual(Set([snapshot.spare(at: morning)?.id, snapshot.spare(at: tomorrow)?.id]).count, 2)
        XCTAssertNil(WidgetSnapshot().spare(at: morning))
    }

    func testAWidgetItemOpensTheMaterialAtItsPlate() {
        let link = item("article:one", piece: 12).deepLink
        XCTAssertEqual(link.scheme, "reed")
        XCTAssertEqual(link.host, "item")
        let components = URLComponents(url: link, resolvingAgainstBaseURL: false)
        XCTAssertEqual(components?.queryItems?.first { $0.name == "id" }?.value, "article:one")
        XCTAssertEqual(components?.queryItems?.first { $0.name == "piece" }?.value, "12")
        XCTAssertEqual(item("video:one", piece: nil).deepLink.absoluteString, "reed://item?id=video:one")
    }

    func testAWidgetItemWithSpecialCharactersRoundTripsItsID() {
        let specialID = "article:https://example.com/a?x=1&y=2#frag & more"
        let link = item(specialID, piece: 7).deepLink

        XCTAssertEqual(link.scheme, "reed")
        XCTAssertEqual(link.host, "item")
        let components = URLComponents(url: link, resolvingAgainstBaseURL: false)
        XCTAssertEqual(components?.queryItems?.first { $0.name == "id" }?.value, specialID)
        XCTAssertEqual(components?.queryItems?.first { $0.name == "piece" }?.value, "7")
    }

    func testASnapshotIsWrittenAndReadBack() throws {
        try XCTSkipIf(WidgetStore.container == nil, "no app group container here")
        let snapshot = WidgetSnapshot(items: [item("a", piece: 3)], spares: [], generatedAt: Date(timeIntervalSince1970: 100))
        WidgetStore.write(snapshot)
        XCTAssertEqual(WidgetStore.read(), snapshot)
    }

    func testUnchangedContinueItemsCauseZeroCoverCopiesWritesAndTimelineReloads() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "widget-dedup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let coverURL = LibraryFile.coverFile(root: root, materialID: "article:1")
        try FileManager.default.createDirectory(at: coverURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("jpg".utf8).write(to: coverURL)

        let io = SpyWidgetIO()
        let input = WidgetSnapshotBuilder.ItemInput(
            id: "article:1",
            title: "Essay",
            source: "Blog",
            progress: 0.4,
            piece: 5,
            coverMaterialID: "article:1",
            kind: "article",
            excerpt: nil
        )
        let now = Date(timeIntervalSince1970: 10_000)

        let firstChanged = await WidgetSnapshotBuilder.writeSnapshotIfChanged(
            existing: io.readSnapshot(),
            base: WidgetSnapshot(),
            continueInputs: [input],
            spareInputs: [input],
            storageURL: root,
            io: io,
            now: now
        )
        XCTAssertTrue(firstChanged)
        if firstChanged {
            io.reloadTimelines()
        }
        XCTAssertEqual(io.counts.writes, 1)
        XCTAssertEqual(io.counts.copies, 1)
        XCTAssertEqual(io.counts.reloads, 1)

        let secondChanged = await WidgetSnapshotBuilder.writeSnapshotIfChanged(
            existing: io.readSnapshot(),
            base: io.readSnapshot() ?? WidgetSnapshot(),
            continueInputs: [input],
            spareInputs: nil,
            storageURL: root,
            io: io,
            now: now.addingTimeInterval(60)
        )
        XCTAssertFalse(secondChanged)
        if secondChanged {
            io.reloadTimelines()
        }
        XCTAssertEqual(io.counts.writes, 1)
        XCTAssertEqual(io.counts.copies, 1)
        XCTAssertEqual(io.counts.reloads, 1)

        let updatedInput = WidgetSnapshotBuilder.ItemInput(
            id: "article:1",
            title: "Essay",
            source: "Blog",
            progress: 0.65,
            piece: 9,
            coverMaterialID: "article:1",
            kind: "article",
            excerpt: nil
        )
        let thirdChanged = await WidgetSnapshotBuilder.writeSnapshotIfChanged(
            existing: io.readSnapshot(),
            base: io.readSnapshot() ?? WidgetSnapshot(),
            continueInputs: [updatedInput],
            spareInputs: nil,
            storageURL: root,
            io: io,
            now: now.addingTimeInterval(120)
        )
        XCTAssertTrue(thirdChanged)
        let stale = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await WidgetSnapshotBuilder.writeSnapshotIfChanged(
                existing: nil,
                base: WidgetSnapshot(),
                continueInputs: [input],
                spareInputs: nil,
                storageURL: root,
                io: io,
                now: now
            )
        }
        let overwritten = await stale.value
        XCTAssertFalse(overwritten)
        XCTAssertEqual(io.readSnapshot()?.items.first?.piece, 9)
        XCTAssertEqual(io.counts.copies, 2)
        if thirdChanged {
            io.reloadTimelines()
        }
        XCTAssertEqual(io.counts.writes, 2)
        XCTAssertEqual(io.counts.reloads, 2)
    }
}

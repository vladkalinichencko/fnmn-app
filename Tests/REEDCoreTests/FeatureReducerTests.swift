import CorePrimitives
import Foundation
import REEDCore
import XCTest

final class FeatureReducerTests: XCTestCase {
    func testNarrationLoadAndPlaybackComposeIndependently() {
        var state = NarrationState()
        NarrationLoad.reduce(&state, action: .start(requestID: 1))
        NarrationLoad.reduce(&state, action: .ready(requestID: 1, piece: 2, currentTime: 5, duration: 60))
        NarrationPlayback.reduce(&state, action: .setRate(1.5))
        NarrationPlayback.reduce(&state, action: .pause)

        XCTAssertEqual(state.rate, 1.5)
        XCTAssertEqual(state.phase, .paused(piece: 2, currentTime: 5, duration: 60, rate: 1.5))
    }

    func testLibraryCollectionsValidatesRenamesAndUpdatesPlacements() throws {
        var collections = LibraryCollections.State()
        try LibraryCollections.reduce(&collections, action: .create("Research"))
        try LibraryCollections.reduce(&collections, action: .add("Research", itemIDs: ["a", "b"]))
        try LibraryCollections.reduce(&collections, action: .rename("Research", to: "Papers"))

        XCTAssertEqual(collections.albums, ["Papers"])
        XCTAssertEqual(collections.placements["a"], ["Papers"])
        XCTAssertEqual(collections.placements["b"], ["Papers"])
        XCTAssertThrowsError(try LibraryCollections.reduce(&collections, action: .create("Papers")))
    }

    func testLibraryAnnotationsAddsAndRemovesAnnotationsWithoutSnapshot() {
        var annotations: [Annotation] = []
        let target = AnnotationTarget(materialID: "doc-1", piece: 0, text: "Hello")
        LibraryAnnotations.reduce(&annotations, action: .note("Key point", target, date: .now))

        XCTAssertEqual(annotations.count, 1)
        let id = annotations[0].id
        LibraryAnnotations.reduce(&annotations, action: .remove(id))
        XCTAssertTrue(annotations.isEmpty)
    }
}

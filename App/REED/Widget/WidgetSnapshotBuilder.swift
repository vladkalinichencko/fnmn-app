import CryptoKit
import REEDCore
import Foundation
import WidgetKit

protocol WidgetSnapshotIO: Sendable {
    func readSnapshot() -> WidgetSnapshot?
    func writeSnapshot(_ snapshot: WidgetSnapshot)
    func hasCover(named name: String) -> Bool
    func storeCover(from source: URL, as name: String)
    func pruneCovers(keeping names: Set<String>)
    func reloadTimelines()
}

struct SystemWidgetSnapshotIO: WidgetSnapshotIO {
    func readSnapshot() -> WidgetSnapshot? {
        WidgetStore.read()
    }

    func writeSnapshot(_ snapshot: WidgetSnapshot) {
        WidgetStore.write(snapshot)
    }

    func hasCover(named name: String) -> Bool {
        WidgetStore.cover(named: name) != nil
    }

    func storeCover(from source: URL, as name: String) {
        WidgetStore.storeCover(from: source, as: name)
    }

    func pruneCovers(keeping names: Set<String>) {
        WidgetStore.pruneCovers(keeping: names)
    }

    func reloadTimelines() {
        WidgetCenter.shared.reloadTimelines(ofKind: "REEDContinue")
    }
}

@MainActor
enum WidgetSnapshotBuilder {
    struct ItemInput: Sendable {
        let id: String
        let title: String
        let source: String?
        let progress: Double
        let piece: Int?
        let coverMaterialID: String?
        let kind: String
        let excerpt: String?
    }

    private struct PlannedItem: Sendable {
        let item: WidgetItem
        let sourceCoverURL: URL?
    }

    @discardableResult
    static func refresh(
        library: LibraryModel,
        io: any WidgetSnapshotIO = SystemWidgetSnapshotIO(),
        now: Date = .now
    ) async -> Bool {
        let existingSnapshot = await readSnapshot(io: io)
        let widgetSnapshot = existingSnapshot ?? WidgetSnapshot()

        let continueInputs = library.queries
            .continueItems(library.progress)
            .prefix(8)
            .map { continueMaterial in
                itemInput(for: continueMaterial, library: library)
            }

        let sparesNeedRefresh = now.timeIntervalSince(widgetSnapshot.sparesChosenAt) > 43_200
        let spareInputs: [ItemInput]? = if widgetSnapshot.spares.isEmpty || sparesNeedRefresh {
            library.queries.items
                .filter { materialItem in
                    materialItem.kind != .hub
                }
                .shuffled()
                .prefix(12)
                .map { materialItem in
                    itemInput(for: materialItem, library: library)
                }
        } else {
            nil
        }

        let didChange = await writeSnapshotIfChanged(
            existing: existingSnapshot,
            base: widgetSnapshot,
            continueInputs: continueInputs,
            spareInputs: spareInputs,
            storageURL: library.storageURL,
            io: io,
            now: now
        )

        if didChange {
            io.reloadTimelines()
        }
        return didChange
    }

    @concurrent
    private static func readSnapshot(io: any WidgetSnapshotIO) async -> WidgetSnapshot? {
        io.readSnapshot()
    }

    @concurrent
    static func writeSnapshotIfChanged(
        existing: WidgetSnapshot?,
        base: WidgetSnapshot,
        continueInputs: [ItemInput],
        spareInputs: [ItemInput]?,
        storageURL: URL,
        io: any WidgetSnapshotIO,
        now: Date = .now
    ) async -> Bool {
        let plannedContinue = continueInputs.map { planItem(from: $0, storageURL: storageURL) }
        let plannedSpares = spareInputs?.map { planItem(from: $0, storageURL: storageURL) }

        let nextItems = plannedContinue.map(\.item)
        let nextSpares = plannedSpares?.map(\.item) ?? base.spares

        let itemsMatch = existing?.items == nextItems
        let sparesMatch = existing?.spares == nextSpares
        let allPlanned = plannedContinue + (plannedSpares ?? [])
        let missingCovers = allPlanned.contains { planned in
            guard let coverName = planned.item.cover, planned.sourceCoverURL != nil else {
                return false
            }
            return !io.hasCover(named: coverName)
        }

        if existing != nil && itemsMatch && sparesMatch && !missingCovers {
            return false
        }

        var copied = Set<String>()
        for planned in allPlanned {
            guard !Task.isCancelled else {
                return false
            }
            if let coverName = planned.item.cover,
               let sourceCoverURL = planned.sourceCoverURL,
               copied.insert(coverName).inserted,
               (!itemsMatch || !sparesMatch || !io.hasCover(named: coverName)) {
                io.storeCover(from: sourceCoverURL, as: coverName)
            }
        }

        guard !Task.isCancelled else {
            return false
        }
        var updatedSnapshot = base
        updatedSnapshot.items = nextItems
        if plannedSpares != nil {
            updatedSnapshot.spares = nextSpares
            updatedSnapshot.sparesChosenAt = now
        }
        updatedSnapshot.generatedAt = now
        io.writeSnapshot(updatedSnapshot)

        let referencedCoverFileNames = Set((updatedSnapshot.items + updatedSnapshot.spares).compactMap(\.cover))
        io.pruneCovers(keeping: referencedCoverFileNames)
        return true
    }

    private static func itemInput(for material: LibraryItem, library: LibraryModel) -> ItemInput {
        let kindName = switch material.kind {
        case .article: "article"
        case .video: "video"
        case .book: "book"
        case .link: "link"
        case .hub: "hub"
        }

        let coverMaterialID: String? = if case let .stored(materialID) = material.cover {
            materialID
        } else {
            nil
        }

        return ItemInput(
            id: material.id,
            title: material.title,
            source: material.source?.name,
            progress: library.progress.readings[material.id]?.progress ?? 0,
            piece: library.position(of: material.id)?.pieceIndex,
            coverMaterialID: coverMaterialID,
            kind: kindName,
            excerpt: material.excerpt
        )
    }

    private nonisolated static func planItem(from input: ItemInput, storageURL: URL) -> PlannedItem {
        let coverPlan = plannedCover(
            itemID: input.id,
            coverMaterialID: input.coverMaterialID,
            storageURL: storageURL
        )
        let item = WidgetItem(
            id: input.id,
            title: input.title,
            source: input.source,
            progress: input.progress,
            piece: input.piece,
            cover: coverPlan?.name,
            kind: input.kind,
            excerpt: input.excerpt
        )
        return PlannedItem(item: item, sourceCoverURL: coverPlan?.sourceURL)
    }

    private nonisolated static func plannedCover(
        itemID: String,
        coverMaterialID: String?,
        storageURL: URL
    ) -> (name: String, sourceURL: URL)? {
        guard let coverMaterialID else {
            return nil
        }

        let sourceCoverURL = LibraryFile.coverFile(root: storageURL, materialID: coverMaterialID)
        guard FileManager.default.fileExists(atPath: sourceCoverURL.path) else {
            return nil
        }

        let hashedCoverFileName = SHA256.hash(data: Data(itemID.utf8))
            .map { byte in
                String(format: "%02x", byte)
            }
            .joined() + ".jpg"
        return (hashedCoverFileName, sourceCoverURL)
    }
}

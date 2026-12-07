import CryptoKit
import REEDCore
import Foundation
import WidgetKit

@MainActor
enum WidgetSnapshotBuilder {
    private struct ItemInput: Sendable {
        let id: String
        let title: String
        let source: String?
        let progress: Double
        let piece: Int?
        let coverMaterialID: String?
        let kind: String
    }

    static func refresh(library: LibraryModel, digests: DigestModel) async {
        let existingSnapshot = await readSnapshot()
        let widgetSnapshot = existingSnapshot ?? WidgetSnapshot()

        let continueInputs = library.queries
            .continueItems(library.progress)
            .prefix(8)
            .map { continueMaterial in
                itemInput(for: continueMaterial, library: library)
            }

        let sparesNeedRefresh = Date.now.timeIntervalSince(widgetSnapshot.sparesChosenAt) > 43_200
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

        let digestSnapshot = digests.current.map { latestDigest in
            WidgetDigest(
                id: latestDigest.id,
                deliveredAt: latestDigest.package.window.to,
                posts: latestDigest.package.posts.compactMap { digestPost in
                    guard let postBody = digestPost.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !postBody.isEmpty else {
                        return nil
                    }
                    return WidgetPost(
                        id: digestPost.id,
                        text: postBody,
                        author: digestPost.author.name,
                        network: digestPost.network.name
                    )
                }
            )
        }

        await writeSnapshot(
            base: widgetSnapshot,
            continueInputs: continueInputs,
            spareInputs: spareInputs,
            digest: digestSnapshot,
            storageURL: library.storageURL
        )

        WidgetCenter.shared.reloadTimelines(ofKind: "REEDContinue")
        WidgetCenter.shared.reloadTimelines(ofKind: "REEDDigest")
    }

    @concurrent
    private static func readSnapshot() async -> WidgetSnapshot? {
        WidgetStore.read()
    }

    @concurrent
    private static func writeSnapshot(
        base: WidgetSnapshot,
        continueInputs: [ItemInput],
        spareInputs: [ItemInput]?,
        digest: WidgetDigest?,
        storageURL: URL
    ) async {
        var widgetSnapshot = base
        widgetSnapshot.items = continueInputs.map {
            widgetItem(from: $0, storageURL: storageURL)
        }
        if let spareInputs {
            widgetSnapshot.spares = spareInputs.map {
                widgetItem(from: $0, storageURL: storageURL)
            }
            widgetSnapshot.sparesChosenAt = .now
        }
        widgetSnapshot.digest = digest
        widgetSnapshot.generatedAt = .now
        WidgetStore.write(widgetSnapshot)

        let referencedCoverFileNames = Set((widgetSnapshot.items + widgetSnapshot.spares).compactMap(\.cover))
        WidgetStore.pruneCovers(keeping: referencedCoverFileNames)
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
            kind: kindName
        )
    }

    private nonisolated static func widgetItem(from input: ItemInput, storageURL: URL) -> WidgetItem {
        WidgetItem(
            id: input.id,
            title: input.title,
            source: input.source,
            progress: input.progress,
            piece: input.piece,
            cover: coverFileName(
                itemID: input.id,
                coverMaterialID: input.coverMaterialID,
                storageURL: storageURL
            ),
            kind: input.kind
        )
    }

    private nonisolated static func coverFileName(
        itemID: String,
        coverMaterialID: String?,
        storageURL: URL
    ) -> String? {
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
        WidgetStore.storeCover(from: sourceCoverURL, as: hashedCoverFileName)
        return hashedCoverFileName
    }
}

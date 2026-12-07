import CryptoKit
import REEDCore
import Foundation
import WidgetKit

@MainActor
enum WidgetSnapshotBuilder {
    static func refresh(library: LibraryModel, digests: DigestModel) async {
        var widgetSnapshot = WidgetStore.read() ?? WidgetSnapshot()

        widgetSnapshot.items = library.queries
            .continueItems(library.progress)
            .prefix(8)
            .map { continueMaterial in
                widgetItem(for: continueMaterial, library: library)
            }

        let sparesNeedRefresh = Date.now.timeIntervalSince(widgetSnapshot.sparesChosenAt) > 43_200
        if widgetSnapshot.spares.isEmpty || sparesNeedRefresh {
            widgetSnapshot.spares = library.queries.items
                .filter { materialItem in
                    materialItem.kind != .hub
                }
                .shuffled()
                .prefix(12)
                .map { materialItem in
                    widgetItem(for: materialItem, library: library)
                }
            widgetSnapshot.sparesChosenAt = .now
        }

        widgetSnapshot.digest = digests.current.map { latestDigest in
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

        widgetSnapshot.generatedAt = .now
        WidgetStore.write(widgetSnapshot)

        let referencedCoverFileNames = Set((widgetSnapshot.items + widgetSnapshot.spares).compactMap(\.cover))
        WidgetStore.pruneCovers(keeping: referencedCoverFileNames)

        WidgetCenter.shared.reloadTimelines(ofKind: "REEDContinue")
        WidgetCenter.shared.reloadTimelines(ofKind: "REEDDigest")
    }

    private static func widgetItem(for material: LibraryItem, library: LibraryModel) -> WidgetItem {
        let kindName = switch material.kind {
        case .article: "article"
        case .video: "video"
        case .book: "book"
        case .link: "link"
        case .hub: "hub"
        }

        return WidgetItem(
            id: material.id,
            title: material.title,
            source: material.source?.name,
            progress: library.progress.readings[material.id]?.progress ?? 0,
            piece: library.position(of: material.id)?.pieceIndex,
            cover: coverFileName(for: material, library: library),
            kind: kindName
        )
    }

    private static func coverFileName(for material: LibraryItem, library: LibraryModel) -> String? {
        guard case let .stored(materialID) = material.cover else {
            return nil
        }

        let sourceCoverURL = LibraryFile.coverFile(root: library.storageURL, materialID: materialID)
        guard FileManager.default.fileExists(atPath: sourceCoverURL.path) else {
            return nil
        }

        let hashedCoverFileName = SHA256.hash(data: Data(material.id.utf8))
            .map { byte in
                String(format: "%02x", byte)
            }
            .joined() + ".jpg"
        WidgetStore.storeCover(from: sourceCoverURL, as: hashedCoverFileName)
        return hashedCoverFileName
    }
}

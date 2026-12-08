import REEDCore
import Foundation
import Observation

enum DigestSyncState: Equatable {
    case idle
    case syncing
}

@MainActor @Observable
final class DigestModel {
    private(set) var state = LoadState.idle
    private(set) var syncState = DigestSyncState.idle
    private(set) var digests: [Digest] = []
    private(set) var index = DigestIndex()
    private(set) var lastError: String?
    private(set) var pendingDownloads: [URL] = []

    var deliveryFailed: Bool {
        lastError != nil
    }

    private let file: DigestFile
    @ObservationIgnored private var sectionsByDigestID: [String: [DigestPackage.NetworkSection]] = [:]
    @ObservationIgnored private var postsByID: [String: (digest: Digest, post: DigestPackage.Post)] = [:]
    @ObservationIgnored private var contextPostsByID: [String: DigestPackage.Post.ContextPost] = [:]
    @ObservationIgnored private var indexSave: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false

    init(file: DigestFile = DigestFile()) {
        self.file = file
    }

    var current: Digest? {
        digests.first
    }

    var folded: Set<DigestFold> {
        index.folded
    }

    func sections(of digest: Digest) -> [DigestPackage.NetworkSection] {
        sectionsByDigestID[digest.id] ?? []
    }

    func digest(of postID: String) -> Digest? {
        postsByID[postID]?.digest
    }

    func post(_ postID: String) -> DigestPackage.Post? {
        postsByID[postID]?.post
    }

    func postEntry(_ postID: String) -> (digest: Digest, post: DigestPackage.Post)? {
        postsByID[postID]
    }

    func contextPost(_ postID: String) -> DigestPackage.Post.ContextPost? {
        contextPostsByID[postID]
    }

    func sync(folder: URL?) async {
        guard syncState == .idle else {
            syncAgain = true
            return
        }

        syncState = .syncing
        defer {
            syncState = .idle
            if syncAgain {
                syncAgain = false
                Task {
                    await sync(folder: folder)
                }
            }
        }

        let wasReady = state == .ready
        if !wasReady {
            state = .loading
        }

        do {
            if !wasReady {
                index = try await file.loadIndex()
            }
            let cachedDigests = try await file.packages(existing: digests)
            applyDigestsIfNeeded(cachedDigests)
            pendingDownloads = []
            lastError = nil

            if let cloudFolderURL = folder {
                let deliveryOutcome = await take(in: cloudFolderURL, cached: cachedDigests)
                lastError = deliveryOutcome.failures.isEmpty
                    ? nil
                    : deliveryOutcome.failures.joined(separator: "; ")
                pendingDownloads = deliveryOutcome.pending
                if !deliveryOutcome.added.isEmpty {
                    let refreshedDigests = try await file.packages(existing: cachedDigests + deliveryOutcome.added)
                    applyDigestsIfNeeded(refreshedDigests)
                }
            }

            state = .ready
        } catch is CancellationError {
            if !wasReady {
                state = .idle
            }
        } catch {
            if wasReady {
                lastError = error.localizedDescription
            } else {
                lastError = nil
                state = .failed(error.localizedDescription)
            }
        }
    }

    func toggleFold(_ fold: DigestFold) {
        if index.folded.remove(fold) == nil {
            index.folded.insert(fold)
        }
        scheduleIndexSave()
    }

    func settle() async {
        try? await file.saveIndex(index)
        indexSave?.cancel()
    }

    private func applyDigestsIfNeeded(_ nextDigests: [Digest]) {
        guard nextDigests != digests else {
            return
        }

        var nextSections: [String: [DigestPackage.NetworkSection]] = [:]
        var nextPosts: [String: (digest: Digest, post: DigestPackage.Post)] = [:]
        var nextContextPosts: [String: DigestPackage.Post.ContextPost] = [:]

        for digest in nextDigests {
            nextSections[digest.id] = digest.package.sections()
            for digestPost in digest.package.posts {
                if nextPosts[digestPost.id] == nil {
                    nextPosts[digestPost.id] = (digest, digestPost)
                }
                if let contextPost = digestPost.context?.post, nextContextPosts[contextPost.id] == nil {
                    nextContextPosts[contextPost.id] = contextPost
                }
            }
        }

        sectionsByDigestID = nextSections
        postsByID = nextPosts
        contextPostsByID = nextContextPosts
        digests = nextDigests
    }

    private func take(in folder: URL, cached: [Digest]) async -> (failures: [String], pending: [URL], added: [Digest]) {
        let deliveryTarget = DigestDeliveries(
            file: file,
            index: index,
            existing: cached
        )
        let syncResult = await DeliverySync.run(deliveryTarget, in: folder)
        index = deliveryTarget.index
        return (syncResult.failures, syncResult.pending, deliveryTarget.added)
    }

    private func scheduleIndexSave() {
        indexSave?.cancel()
        indexSave = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
            await self?.saveIndexNow()
        }
    }

    private func saveIndexNow() async {
        try? await file.saveIndex(index)
    }
}

@MainActor
private final class DigestDeliveries: DeliveryTarget {
    let subfolder = "digests"
    private let file: DigestFile
    private var unpacked: Set<String>
    private let existingDigests: [Digest]
    private var imported: [String: String]
    private(set) var added: [Digest] = []
    var index: DigestIndex

    init(file: DigestFile, index: DigestIndex, existing: [Digest]) {
        self.file = file
        self.index = index
        self.existingDigests = existing
        self.unpacked = Set(existing.map(\.id))
        let importedPairs = index.imported.map { importedRecord in
            (importedRecord.file, importedRecord.id)
        }
        imported = Dictionary(importedPairs, uniquingKeysWith: { first, _ in first })
    }

    func changed(_ archives: [URL]) async throws -> [URL] {
        archives.filter { archiveURL in
            guard let importedDigestID = imported[archiveURL.lastPathComponent] else {
                return true
            }
            return !unpacked.contains(importedDigestID)
        }
    }

    func add(_ archive: URL, index: Int, total: Int) async throws {
        let importedDigest = try await file.add(tar: archive)
        added.append(importedDigest)
        unpacked.insert(importedDigest.id)
        if imported.updateValue(importedDigest.id, forKey: archive.lastPathComponent) == nil {
            self.index.imported.append(
                .init(file: archive.lastPathComponent, id: importedDigest.id, at: .now)
            )
        }
    }

    func finish(_ archives: [URL]) async throws {
        guard !archives.isEmpty, !added.isEmpty else {
            return
        }
        try await file.evict(keeping: 4, existing: existingDigests + added)
        try await file.saveIndex(index)
    }
}

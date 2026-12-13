import REEDCore
import Foundation
import os

enum SyncLog {
    static let library = Logger(subsystem: "local.reed.reader", category: "LibrarySync")
}

@MainActor
protocol DeliveryTarget {
    var subfolder: String {
        get
    }
    func changed(_ archives: [URL]) async throws -> [URL]
    func add(_ archive: URL, index: Int, total: Int) async throws
    func finish(_ archives: [URL]) async throws
}

@MainActor
enum DeliverySync {
    static func run(
        _ target: some DeliveryTarget,
        in folder: URL,
        storage: (any LibraryStoragePort)? = nil,
        download: ((URL) async throws -> Void)? = nil
    ) async -> (failures: [String], pending: [URL]) {
        guard !Task.isCancelled else {
            return ([], [])
        }

        let port = storage ?? DevFolderStorage(platform: .mac, overrideRoot: folder)
        let archiveURLs: [URL]
        do {
            archiveURLs = try await port.enumerateEntries(in: target.subfolder)
                .filter { !$0.isDirectory && $0.url.pathExtension == "tar" }
                .map(\.url)
        } catch is CancellationError {
            return ([], [])
        } catch {
            return (["the \(target.subfolder) folder could not be read: \(error.localizedDescription)"], [])
        }

        guard !Task.isCancelled else {
            return ([], [])
        }

        let changedArchiveURLs: [URL]
        do {
            changedArchiveURLs = try await target.changed(archiveURLs)
        } catch is CancellationError {
            return ([], [])
        } catch {
            return (["the \(target.subfolder) index could not be read: \(error.localizedDescription)"], [])
        }

        SyncLog.library.log("Changed \(target.subfolder, privacy: .public): \(changedArchiveURLs.map(\.lastPathComponent), privacy: .public)")

        var failureMessages: [String] = []
        var pendingArchiveURLs: [URL] = []

        for (archiveIndex, archiveURL) in changedArchiveURLs.enumerated() {
            if Task.isCancelled {
                return (failureMessages, pendingArchiveURLs)
            }
            do {
                if let download {
                    try await download(archiveURL)
                } else {
                    try await port.requestDownload(of: archiveURL)
                }
                if Task.isCancelled {
                    return (failureMessages, pendingArchiveURLs)
                }
                try await target.add(archiveURL, index: archiveIndex, total: changedArchiveURLs.count)
                SyncLog.library.log("Imported \(archiveURL.lastPathComponent, privacy: .public)")
            } catch is CancellationError {
                return (failureMessages, pendingArchiveURLs)
            } catch CloudFolderError.notDownloaded(_, _) {
                pendingArchiveURLs.append(archiveURL)
                SyncLog.library.log("Pending \(archiveURL.lastPathComponent, privacy: .public): waiting for iCloud")
            } catch {
                failureMessages.append("\(archiveURL.lastPathComponent): \(error.localizedDescription)")
                SyncLog.library.error("Failed \(archiveURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        guard !Task.isCancelled else {
            return (failureMessages, pendingArchiveURLs)
        }

        do {
            try await target.finish(archiveURLs)
        } catch is CancellationError {
            return (failureMessages, pendingArchiveURLs)
        } catch {
            failureMessages.append("the \(target.subfolder) folder could not be finished: \(error.localizedDescription)")
        }

        return (failureMessages, pendingArchiveURLs)
    }
}

enum DeliverySyncError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case let .failed(message):
            message
        }
    }
}

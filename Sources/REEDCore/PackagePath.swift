import Foundation

public enum PackagePath {
    public static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, path != ".", !path.hasPrefix("/") else {
            return false
        }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    public static func resolves(_ path: String, in folder: URL) -> URL? {
        guard isSafe(path) else {
            return nil
        }
        let standardizedFolder = folder.standardizedFileURL
        let standardizedDestination = standardizedFolder.appending(path: path).standardizedFileURL
        guard standardizedDestination.path == standardizedFolder.path
                || standardizedDestination.path.hasPrefix(standardizedFolder.path + "/") else {
            return nil
        }
        return standardizedDestination
    }
}

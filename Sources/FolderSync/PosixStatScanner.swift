import Darwin
import Foundation

public enum DiskFileStatus: Equatable, Sendable {
    case missing
    case pendingCloud
    case local(modified: Date, size: Int)
}

public enum PosixStatScanner {
    public static func inspectFile(
        at url: URL,
        placeholderName: String,
        in folderURL: URL
    ) -> DiskFileStatus {
        var statBuffer = stat()
        if lstat(url.path, &statBuffer) != 0 {
            let placeholderURL = folderURL.appending(path: placeholderName)
            return FileManager.default.fileExists(atPath: placeholderURL.path) ? .pendingCloud : .missing
        }
        if (statBuffer.st_flags & UInt32(SF_DATALESS)) != 0 {
            return .pendingCloud
        }
        let modified = Date(
            timeIntervalSince1970: Double(statBuffer.st_mtimespec.tv_sec)
                + Double(statBuffer.st_mtimespec.tv_nsec) / 1_000_000_000
        )
        return .local(modified: modified, size: Int(statBuffer.st_size))
    }

    public static func modificationDate(of file: URL) -> Date? {
        var fileStat = stat()
        guard lstat(file.path, &fileStat) == 0 else {
            return nil
        }
        return Date(
            timeIntervalSince1970: Double(fileStat.st_mtimespec.tv_sec)
                + Double(fileStat.st_mtimespec.tv_nsec) / 1_000_000_000
        )
    }
}

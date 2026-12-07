import Foundation

public enum YouTube {
    public static func videoID(in url: URL) -> String? {
        let host = (url.host ?? "").lowercased()
        if host == "youtu.be" {
            let candidate = url.path.split(separator: "/").first.map(String.init) ?? ""
            return isVideoID(candidate) ? candidate : nil
        }
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") else {
            return nil
        }

        if let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           let videoQueryValue = queryItems.first(where: { $0.name == "v" })?.value,
           isVideoID(videoQueryValue) {
            return videoQueryValue
        }

        let pathSegments = url.path.split(separator: "/").map(String.init)
        if pathSegments.count >= 2,
           ["embed", "shorts", "live", "v"].contains(pathSegments[0]),
           isVideoID(pathSegments[1]) {
            return pathSegments[1]
        }
        return nil
    }

    private static func isVideoID(_ value: String) -> Bool {
        value.count == 11 && value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }
}

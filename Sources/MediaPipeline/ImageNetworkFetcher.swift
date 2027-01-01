import Foundation

public struct ImageFetcher: @unchecked Sendable {
    public static let shared = ImageFetcher(session: .shared)
    let session: URLSession

    public init(session: URLSession) {
        self.session = session
    }

    func fetchRemoteData(from url: URL) async -> Data? {
        if let data = await downloadSuccessData(from: url) {
            return data
        }
        guard !Task.isCancelled,
              url.host == "i.ytimg.com",
              url.lastPathComponent == "maxresdefault.jpg" else {
            return nil
        }
        let fallbackURL = url.deletingLastPathComponent().appending(path: "mqdefault.jpg")
        return await downloadSuccessData(from: fallbackURL)
    }

    private func downloadSuccessData(from url: URL) async -> Data? {
        guard let (data, response) = try? await session.data(from: url), !Task.isCancelled else {
            return nil
        }
        if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            return nil
        }
        return data
    }
}

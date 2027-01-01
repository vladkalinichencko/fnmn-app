import Foundation

public enum RemoteEndpoint {
    public static func acceptsService(_ url: URL) -> Bool {
        if url.scheme == "https" {
            return true
        }
        guard url.scheme == "http", let host = url.host?.lowercased() else {
            return false
        }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    public static func authorizedRequest(
        endpoint: URL,
        token: String,
        path: String,
        method: String = "GET",
        body: Data? = nil,
        contentType: String? = nil,
        timeout: TimeInterval? = nil
    ) -> URLRequest {
        var request = URLRequest(url: endpoint.appending(path: path))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if let timeout {
            request.timeoutInterval = timeout
        }
        request.httpBody = body
        return request
    }
}

public struct RemoteErrorInfo: Equatable, Sendable {
    public let code: String
    public let summary: String
    public let detail: String

    public init(code: String, summary: String, detail: String) {
        self.code = code
        self.summary = summary
        self.detail = detail
    }

    public static func classify(urlError: URLError, serviceName: String = "server") -> RemoteErrorInfo {
        let detail = "URLError(\(urlError.code.rawValue)): \(urlError.localizedDescription)"
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost:
            return RemoteErrorInfo(code: "network_offline", summary: "No internet connection.", detail: detail)
        case .timedOut:
            return RemoteErrorInfo(code: "timeout", summary: "The request timed out.", detail: detail)
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
            return RemoteErrorInfo(code: "server_unreachable", summary: "Could not reach \(serviceName).", detail: detail)
        case .userAuthenticationRequired:
            return RemoteErrorInfo(code: "unauthorized", summary: "\(serviceName) rejected your access token.", detail: detail)
        default:
            return RemoteErrorInfo(code: "network_error", summary: "A network error interrupted the request.", detail: detail)
        }
    }
}

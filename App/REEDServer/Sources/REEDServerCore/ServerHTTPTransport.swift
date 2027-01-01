import Foundation

final class ServerHTTPTransport: @unchecked Sendable {
    private static let maxUploadBytes = 500 * 1024 * 1024

    private let baseURL: URL
    private let jobsStateDirectory: URL
    private let keychain: ServerKeychainStore
    private let session: URLSession
    private let healthSession: URLSession

    init(
        baseURL: URL,
        jobsStateDirectory: URL,
        keychain: ServerKeychainStore
    ) {
        self.baseURL = baseURL
        self.jobsStateDirectory = jobsStateDirectory
        self.keychain = keychain

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 15
        sessionConfig.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: sessionConfig)

        let healthConfig = URLSessionConfiguration.ephemeral
        healthConfig.timeoutIntervalForRequest = 2.5
        healthConfig.timeoutIntervalForResource = 5
        self.healthSession = URLSession(configuration: healthConfig)
    }

    func checkLocalHealth(token: String) async throws -> (healthy: Bool, modules: [ServerModuleStatus]) {
        let endpoint = baseURL.appendingPathComponent("health")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await healthSession.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ServerControlError(
                    summary: "Received an invalid response from the local server.",
                    code: "invalid_response",
                    technicalDetail: "GET \(endpoint.absoluteString) did not return an HTTPURLResponse."
                )
            }
            if http.statusCode == 200 {
                return (true, ServerWireDecoder.decodeHealthModules(from: data))
            }
            if http.statusCode == 401 {
                keychain.invalidateCache()
                throw ServerControlError(
                    summary: "Server rejected the Keychain token.",
                    code: "unauthorized",
                    technicalDetail: httpDetail(request: request, status: http.statusCode, data: data)
                )
            }
            throw ServerControlError(
                summary: "Local server returned HTTP \(http.statusCode).",
                code: "http_\(http.statusCode)",
                technicalDetail: httpDetail(request: request, status: http.statusCode, data: data)
            )
        } catch let error as ServerControlError {
            throw error
        } catch let urlError as URLError {
            if isServerOfflineError(urlError) {
                return (false, [])
            }
            throw ServerControlError(
                summary: "Could not reach the local REED server.",
                code: "network_error",
                technicalDetail: "GET \(endpoint.absoluteString): \(urlError)"
            )
        } catch {
            throw ServerControlError(
                summary: "Could not reach the local REED server.",
                code: "network_error",
                technicalDetail: "GET \(endpoint.absoluteString): \(error)"
            )
        }
    }

    func queryNarrationStatus(token: String) async -> NarrationBackendStatus {
        let endpoint = baseURL
            .appendingPathComponent("narration")
            .appendingPathComponent("status")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        do {
            let data = try await performAuthorizedRequest(
                request,
                failureSummary: "Could not read audio narration status."
            )
            return try ServerWireDecoder.decodeNarrationStatus(from: data)
        } catch {
            let diagnostic = ServerControlError.from(
                error,
                fallbackSummary: "Could not read audio narration status."
            )
            return .unknown(diagnostic)
        }
    }

    func submitWebsite(url: URL, folders: [String]) async throws -> ServerJob {
        let token = try await keychain.readToken()
        let endpoint = baseURL
            .appendingPathComponent("jobs")
            .appending(queryItems: [URLQueryItem(name: "companion", value: "true")])
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = SubmitWebsitePayload(url: url.absoluteString, folders: folders)
        request.httpBody = try JSONEncoder().encode(body)

        let data = try await performAuthorizedRequest(
            request,
            failureSummary: "Could not submit website to REED server."
        )
        do {
            return try ServerWireDecoder.decodeJob(
                from: data,
                overrideSource: .website(url: url.absoluteString, folders: folders)
            )
        } catch {
            throw ServerControlError(
                summary: "REED server returned an unexpected response.",
                code: "invalid_response",
                technicalDetail: "POST /jobs decode failed: \(error)"
            )
        }
    }

    func importFile(at fileURL: URL) async throws -> ServerJob {
        let fileSize: Int
        do {
            fileSize = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        } catch {
            throw ServerControlError(
                summary: "Could not read '\(fileURL.lastPathComponent)'.",
                code: "file_unreadable",
                technicalDetail: "Reading \(fileURL.path) failed: \(error)"
            )
        }
        if fileSize > Self.maxUploadBytes {
            throw ServerControlError(
                summary: "File is larger than the 500 MB upload limit.",
                code: "file_too_large",
                technicalDetail: "\(fileURL.lastPathComponent) is \(fileSize) bytes."
            )
        }

        let token = try await keychain.readToken()
        guard var components = URLComponents(
            url: baseURL.appendingPathComponent("files"),
            resolvingAgainstBaseURL: false
        ) else {
            throw ServerControlError(
                summary: "Could not prepare upload address.",
                code: "invalid_endpoint",
                technicalDetail: "Failed to create URLComponents for /files."
            )
        }
        components.queryItems = [
            URLQueryItem(name: "name", value: fileURL.lastPathComponent),
            URLQueryItem(name: "companion", value: "true")
        ]
        guard let endpoint = components.url else {
            throw ServerControlError(
                summary: "Could not prepare upload address.",
                code: "invalid_endpoint",
                technicalDetail: "URLComponents.url was nil for file \(fileURL.lastPathComponent)."
            )
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

        let data = try await performAuthorizedRequest(
            request,
            upload: fileURL,
            failureSummary: "Could not upload '\(fileURL.lastPathComponent)' to REED server."
        )
        do {
            return try ServerWireDecoder.decodeJob(
                from: data,
                overrideSource: .localFile(fileURL: fileURL)
            )
        } catch {
            throw ServerControlError(
                summary: "REED server returned an unexpected response.",
                code: "invalid_response",
                technicalDetail: "POST /files decode failed: \(error)"
            )
        }
    }

    func fetchLiveJobs() async -> [ServerJob]? {
        guard let token = try? await keychain.readToken() else {
            return nil
        }
        let endpoint = baseURL.appendingPathComponent("jobs")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let data = try? await performAuthorizedRequest(
            request,
            using: healthSession,
            failureSummary: "Could not list server jobs."
        ) else {
            return nil
        }
        guard let decoded = try? ServerWireDecoder.decodeJobs(from: data, updatedAt: Date()) else {
            return nil
        }
        return decoded.map { job in
            let stateFile = jobsStateDirectory.appendingPathComponent("\(job.id).json", isDirectory: false)
            let values = try? stateFile.resourceValues(forKeys: [.contentModificationDateKey])
            if let modifiedAt = values?.contentModificationDate {
                return ServerJob(
                    id: job.id,
                    source: job.source,
                    phase: job.phase,
                    updatedAt: modifiedAt
                )
            }
            return job
        }
    }

    func cancelJob(id: String) async throws {
        let token = try await keychain.readToken()
        let endpoint = baseURL
            .appendingPathComponent("jobs")
            .appendingPathComponent(id)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        _ = try await performAuthorizedRequest(
            request,
            failureSummary: "Could not cancel job on REED server."
        )
    }

    private func performAuthorizedRequest(
        _ request: URLRequest,
        upload: URL? = nil,
        using activeSession: URLSession? = nil,
        failureSummary: String
    ) async throws -> Data {
        let transport = activeSession ?? session
        do {
            let (data, response) = if let upload {
                try await transport.upload(for: request, fromFile: upload)
            } else {
                try await transport.data(for: request)
            }
            guard let http = response as? HTTPURLResponse else {
                throw ServerControlError(
                    summary: failureSummary,
                    code: "invalid_response",
                    technicalDetail: "Non-HTTP response for \(request.url?.absoluteString ?? "unknown")"
                )
            }
            if (200..<300).contains(http.statusCode) {
                return data
            }
            let summary: String
            let code: String
            switch http.statusCode {
            case 401:
                keychain.invalidateCache()
                summary = "Server rejected the Keychain token."
                code = "unauthorized"
            case 404:
                summary = "Requested server item was not found."
                code = "not_found"
            case 413:
                summary = "File is larger than the server upload limit."
                code = "file_too_large"
            case 503:
                summary = "Server token is not configured on the running daemon."
                code = "service_unavailable"
            default:
                summary = "\(failureSummary) (HTTP \(http.statusCode))"
                code = "http_\(http.statusCode)"
            }
            throw ServerControlError(
                summary: summary,
                code: code,
                technicalDetail: httpDetail(request: request, status: http.statusCode, data: data)
            )
        } catch let error as ServerControlError {
            throw error
        } catch let urlError as URLError {
            let summary = isServerOfflineError(urlError)
                ? "REED server is offline. Start the server first."
                : failureSummary
            throw ServerControlError(
                summary: summary,
                code: isServerOfflineError(urlError) ? "server_offline" : "network_error",
                technicalDetail: "\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? ""): \(urlError)"
            )
        } catch {
            throw ServerControlError(
                summary: failureSummary,
                code: "network_error",
                technicalDetail: "\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? ""): \(error)"
            )
        }
    }

    private func isServerOfflineError(_ error: URLError) -> Bool {
        switch error.code {
        case .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet, .timedOut:
            return true
        default:
            return false
        }
    }

    private func httpDetail(request: URLRequest, status: Int, data: Data) -> String {
        let method = request.httpMethod ?? "GET"
        let urlString = request.url?.absoluteString ?? "unknown"
        let bodyText = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if bodyText.isEmpty {
            return "\(method) \(urlString) returned HTTP \(status)"
        }
        return "\(method) \(urlString) returned HTTP \(status): \(bodyText)"
    }
}

private struct SubmitWebsitePayload: Encodable {
    let url: String
    let folders: [String]
}

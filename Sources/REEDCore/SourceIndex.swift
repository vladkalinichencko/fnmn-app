import Foundation

struct SourceIndex {
    private struct Home {
        let path: [String]
        let ref: SourceRef
    }

    private var saved: [String: SourceRef] = [:]
    private var homes: [String: [Home]] = [:]
    private var sites: [String: SourceRef] = [:]

    init(catalog: BrowserCatalog?, declared: [PageSource] = []) {
        for source in catalog?.sources ?? [] {
            let sourceRef = SourceRef(name: source.name, homepage: URL(string: source.url))
            for material in source.materials {
                for savedURL in [material.url] + material.savedURLs {
                    saved[Self.key(savedURL)] = sourceRef
                }
            }
            if let homepage = sourceRef.homepage {
                enter(sourceRef, at: homepage)
            }
        }
        for page in declared {
            guard let host = page.homepage.host() else {
                continue
            }
            let sourceRef = SourceRef(name: page.name ?? Self.siteName(host), homepage: page.homepage)
            enter(sourceRef, at: page.homepage)
        }
    }

    mutating func source(for url: URL) -> SourceRef? {
        if let knownSource = saved[Self.key(url)] {
            return knownSource
        }
        guard let host = url.host(), let normalizedHost = Self.hostKey(url) else {
            return nil
        }
        let urlSegments = Self.segments(url)
        let matchingHomes = homes[normalizedHost]?.filter { urlSegments.starts(with: $0.path) }
        if let bestHome = matchingHomes?.max(by: { $0.path.count < $1.path.count }) {
            return bestHome.ref
        }
        if let knownSite = sites[normalizedHost] {
            return knownSite
        }
        let fallbackRef = SourceRef(
            name: Self.siteName(host),
            homepage: URL(string: "\(url.scheme ?? "https")://\(host)")
        )
        sites[normalizedHost] = fallbackRef
        return fallbackRef
    }

    private mutating func enter(_ ref: SourceRef, at page: URL) {
        guard let normalizedHost = Self.hostKey(page) else {
            return
        }
        let urlSegments = Self.segments(page)
        guard !homes[normalizedHost, default: []].contains(where: { $0.path == urlSegments }) else {
            return
        }
        homes[normalizedHost, default: []].append(Home(path: urlSegments, ref: ref))
    }

    private static func hostKey(_ url: URL) -> String? {
        guard let host = url.host()?.lowercased() else {
            return nil
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func segments(_ url: URL) -> [String] {
        url.pathComponents.filter { $0 != "/" }
    }

    static func siteName(_ host: String) -> String {
        let hostLabels = host.split(separator: ".").filter { $0 != "www" }
        guard hostLabels.count > 1 else {
            return host
        }
        if hostLabels.suffix(2).joined(separator: ".") == "github.io" {
            return String(hostLabels[0])
        }
        let secondLevelDomains = ["co", "com", "org", "ac", "net"]
        if hostLabels.count > 2, secondLevelDomains.contains(String(hostLabels[hostLabels.count - 2])) {
            return String(hostLabels[hostLabels.count - 3])
        }
        return String(hostLabels[hostLabels.count - 2])
    }

    static func key(_ url: String) -> String {
        URL(string: url).map(key) ?? url
    }

    static func key(_ url: URL) -> String {
        if let videoID = YouTube.videoID(in: url) {
            return "youtube:\(videoID)"
        }
        return url.withoutFragment.absoluteString
    }
}

extension URL {
    public var withoutFragment: URL {
        guard fragment != nil, var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
            return self
        }
        components.fragment = nil
        return components.url ?? self
    }
}

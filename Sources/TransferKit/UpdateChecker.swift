import Foundation

/// Asks GitHub whether a newer release exists. It only reads the public "latest release" record;
/// it never downloads or installs anything. The user opens the release page themselves.
public struct UpdateChecker: Sendable {
    public enum Result: Equatable, Sendable {
        case upToDate(current: String)
        case available(version: String, url: URL)
        case failed(String)
    }

    public static let defaultEndpoint = URL(string: "https://api.github.com/repos/pingponghero/android-photo-import/releases/latest")!

    private let endpoint: URL
    private let fetch: @Sendable (URL) async throws -> Data

    public init(endpoint: URL = UpdateChecker.defaultEndpoint,
                fetch: @escaping @Sendable (URL) async throws -> Data = UpdateChecker.liveFetch) {
        self.endpoint = endpoint
        self.fetch = fetch
    }

    /// A plain request: no cookies, no cache, no identifying headers beyond a generic client name.
    public static let liveFetch: @Sendable (URL) async throws -> Data = { url in
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("AndroidPhotoImport", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw NSError(domain: "UpdateChecker", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: http.statusCode == 404 ? "No releases have been published yet." : "GitHub answered with status \(http.statusCode)."])
        }
        return data
    }

    public func check(currentVersion: String) async -> Result {
        do {
            let data = try await fetch(endpoint)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else {
                return .failed("The answer from GitHub wasn't what the app expected.")
            }
            let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            return Self.isNewer(latest, than: currentVersion) ? .available(version: latest, url: page) : .upToDate(current: currentVersion)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// "0.10.0" > "0.9.2". Pre-release suffixes ("-beta") are ignored for the comparison.
    public static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: "-").first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? [] }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

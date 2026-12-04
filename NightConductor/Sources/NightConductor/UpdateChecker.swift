import Foundation

/// Checks GitHub Releases for a newer version. Unauthenticated and read-only:
/// it sends no user data, just reads the public latest-release tag. Throttled
/// so it can't rate-limit GitHub's API (60 req/hr/IP unauthenticated).
enum UpdateChecker {
    static let latestReleaseURL =
        URL(string: "https://api.github.com/repos/jkkorn/Night-Conductor/releases/latest")!
    static let releasesPage = "https://github.com/jkkorn/Night-Conductor/releases/latest"
    static let minCheckInterval: TimeInterval = 6 * 3600 // at most every 6h (auto)

    struct Release: Equatable {
        let version: String   // normalized, no leading "v"
        let url: String       // release page to open
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    /// Is `latest` a newer semantic version than `current`? Compares numeric
    /// components left to right, tolerating a "v" prefix and missing parts.
    static func isNewer(_ latest: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.drop(while: { !$0.isNumber })
                .split(separator: ".")
                .map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let a = parts(latest), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Fetch the latest published release, or nil on any failure (offline,
    /// rate-limited, malformed). Never throws — a failed check is a no-op.
    static func fetchLatest() async -> Release? {
        var request = URLRequest(url: latestReleaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        guard
            let (data, response) = try? await URLSession.shared.data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200,
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let tag = object["tag_name"] as? String
        else { return nil }
        return release(tag: tag, htmlURL: object["html_url"] as? String)
    }

    /// Longest tag ever shown in the menu; a response could carry anything.
    static let maxShownVersion = 20

    /// A release from the response's tag. A well-formed tag ("v1.2.0") gets
    /// its page built here; anything else falls back to the vetted link and
    /// is shortened before it reaches the UI.
    static func release(tag: String, htmlURL: String?) -> Release {
        let version = String((tag.hasPrefix("v") ? String(tag.dropFirst()) : tag).prefix(maxShownVersion))
        guard isValidTag(tag) else { return Release(version: version, url: safeReleaseURL(htmlURL)) }
        return Release(version: version, url: "https://github.com/jkkorn/Night-Conductor/releases/tag/\(tag)")
    }

    /// `v1.2`, `1.2.3`, `v1.2.3.4`: digits and dots only, nothing to escape.
    static func isValidTag(_ tag: String) -> Bool {
        tag.range(of: #"^v?[0-9]{1,6}(\.[0-9]{1,6}){1,3}$"#, options: .regularExpression) != nil
    }

    /// The release link comes from a network response, and the UI opens it.
    /// Only ever open this repo's release pages over HTTPS; anything else
    /// (another host, file://, a lookalike repo) falls back to the known page.
    static func safeReleaseURL(_ raw: String?) -> String {
        guard let raw, let components = URLComponents(string: raw),
              components.scheme == "https", components.host == "github.com",
              components.path.hasPrefix("/jkkorn/Night-Conductor/releases/"),
              // no climbing out of /releases/ with "..", raw or percent-encoded
              !components.percentEncodedPath.contains(".."),
              !components.percentEncodedPath.lowercased().contains("%2e"),
              !components.path.contains("..")
        else { return releasesPage }
        return raw
    }
}

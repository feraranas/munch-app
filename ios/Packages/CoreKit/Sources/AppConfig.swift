import Foundation

/// Immutable app configuration resolved from the environment (Info.plist),
/// never hardcoded per build flavor beyond the xcconfig that feeds it.
/// Matches the repo convention of env-driven config
/// (see frontend/src/config/environment.ts for the web equivalent).
public struct AppConfig: Sendable, Equatable {
    /// Backend base URL, e.g. http://localhost:8080 in Dev.
    public let baseURL: URL

    public init(baseURL: URL) {
        self.baseURL = baseURL
    }

    /// Loads configuration from the main bundle's Info.plist keys
    /// (`MunchAPIScheme` / `MunchAPIHost` / `MunchAPIPort`), which the flavor
    /// xcconfigs inject. Scheme/host are split because "//" would start a
    /// comment inside .xcconfig files, making full URLs impossible there.
    /// Falls back to the local backend so a misconfigured build still runs
    /// against localhost.
    public static func load(bundle: Bundle = .main) -> AppConfig {
        load(infoDictionary: bundle.infoDictionary)
    }

    public static func load(infoDictionary: [String: Any]?) -> AppConfig {
        let scheme = infoDictionary?["MunchAPIScheme"] as? String
        let host = infoDictionary?["MunchAPIHost"] as? String
        let port = (infoDictionary?["MunchAPIPort"] as? String).flatMap { Int($0) }
            ?? (infoDictionary?["MunchAPIPort"] as? Int)

        var components = URLComponents()
        components.scheme = scheme.flatMap(Self.validScheme)
        components.host = host
        components.port = port

        if let url = components.url, url.scheme != nil, url.host != nil {
            return AppConfig(baseURL: url)
        }
        return AppConfig(baseURL: Self.defaultBaseURL)
    }

    private static func validScheme(_ raw: String) -> String? {
        ["http", "https"].contains(raw.lowercased()) ? raw.lowercased() : nil
    }

    /// The local Go backend started by `make dev` / `munchctl launch`.
    public static let defaultBaseURL = URL(string: "http://localhost:8080")!
}

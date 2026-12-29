import Foundation

/// Where the server is, read from the Info.plist key that `Config/Shared.xcconfig` (and the git-ignored
/// `Local.xcconfig`) fills in at build time. Nothing secret goes in there: anyone can read an app's files.
struct AppConfig: Equatable {
    let server: URL

    /// Nil when the address is missing or not allowed, so the app can say so instead of crashing.
    /// Only https, or this Mac while developing: everything the app sends carries the person's token. And no path:
    /// the server's addresses begin with /v1.
    init?(info: [String: Any]?) {
        let text = (info?["MerindeServer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: text), let host = url.host(), !host.isEmpty, url.user() == nil, url.query() == nil, url.fragment() == nil,
            ["", "/"].contains(url.path())
        else { return nil }
        switch url.scheme?.lowercased() {
        case "https": break
        case "http" where ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()): break
        default: return nil
        }
        server = url
    }

    static var current: AppConfig? { AppConfig(info: Bundle.main.infoDictionary) }
}

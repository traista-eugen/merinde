import Foundation

/// Backend settings, read from Info.plist keys that `Config/Shared.xcconfig` (and the git-ignored
/// `Local.xcconfig`) fill in at build time. The key is the publishable (anon) key; it is safe in the
/// app because Row Level Security guards the data. Never put a secret or service-role key here.
struct AppConfig: Equatable {
    let supabaseURL: URL
    let supabaseKey: String

    /// Returns nil when the URL or key is missing or malformed, so the app can say so
    /// instead of crashing.
    init?(info: [String: Any]?) {
        let urlString = (info?["SupabaseURL"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let key = (info?["SupabaseKey"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // The values in Local.xcconfig.example count as missing, so an unedited copy shows the config screen.
        guard !urlString.isEmpty, !key.isEmpty,
              !urlString.uppercased().contains("YOUR-PROJECT-REF"), key.uppercased() != "YOUR-PUBLISHABLE-KEY",
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty
        else { return nil }
        self.supabaseURL = url
        self.supabaseKey = key
    }

    static var current: AppConfig? { AppConfig(info: Bundle.main.infoDictionary) }
}

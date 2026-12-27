import Foundation
import Supabase

enum SupabaseBackend {
    /// One client for the whole app, so auth and data requests share the signed-in session.
    static func makeClient(config: AppConfig) -> SupabaseClient {
        SupabaseClient(
            supabaseURL: config.supabaseURL,
            supabaseKey: config.supabaseKey,
            // Opened offline with an expired token, the person stays signed in: the SDK hands over the
            // stored session at once and refreshes it later. If the refresh is refused, it signs them out.
            options: SupabaseClientOptions(auth: .init(emitLocalSessionAsInitialSession: true))
        )
    }
}

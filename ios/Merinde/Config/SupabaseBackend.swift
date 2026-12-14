import Foundation
import Supabase

enum SupabaseBackend {
    /// One client for the whole app, so auth and data requests share the signed-in session.
    static func makeClient(config: AppConfig) -> SupabaseClient {
        SupabaseClient(supabaseURL: config.supabaseURL, supabaseKey: config.supabaseKey)
    }
}

import Foundation

enum SignUpOutcome: Equatable, Sendable {
    case signedIn
    /// The project requires a confirmed email first; no session yet.
    case confirmationRequired
}

/// What the app needs from the backend's auth. `SupabaseAuthService` is the real one;
/// tests use a fake.
protocol AuthService: Sendable {
    /// The current user first (nil when signed out), then every change.
    func stateChanges() -> AsyncStream<AuthUser?>
    func signIn(email: String, password: String) async throws
    func signUp(email: String, password: String) async throws -> SignUpOutcome
    /// `nonce` is the raw nonce whose SHA-256 was sent to Apple with the request.
    func signInWithApple(idToken: String, nonce: String) async throws
    func signOut() async throws
}

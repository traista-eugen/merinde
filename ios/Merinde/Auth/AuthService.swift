import Foundation

/// What the app needs for accounts. `APIAuthService` is the real one; tests use a fake. New accounts are made on
/// the server until confirmation emails exist ([#52](https://github.com/traista-eugen/merinde/issues/52)).
protocol AuthService: Sendable {
    /// The current user first (nil when signed out), then every change.
    func stateChanges() -> AsyncStream<AuthUser?>
    func signIn(email: String, password: String) async throws
    /// `nonce` is the raw nonce whose SHA-256 was sent to Apple with the request.
    func signInWithApple(idToken: String, nonce: String) async throws
    /// Works at once, also without internet.
    func signOut()
}

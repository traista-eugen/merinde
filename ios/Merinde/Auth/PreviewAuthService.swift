#if DEBUG
import Foundation

/// A signed-in fake for SwiftUI previews. Never used by the app.
struct PreviewAuthService: AuthService {
    func stateChanges() -> AsyncStream<AuthUser?> {
        AsyncStream { continuation in
            continuation.yield(AuthUser(id: UUID(), email: "ana@example.com"))
            continuation.finish()
        }
    }
    func signIn(email: String, password: String) async throws {}
    func signUp(email: String, password: String) async throws -> SignUpOutcome { .signedIn }
    func signInWithApple(idToken: String, nonce: String) async throws {}
    func signOut() async throws {}
}
#endif

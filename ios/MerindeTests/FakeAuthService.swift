import Foundation
@testable import Merinde

/// Scripted stand-in for the backend. Tests set it up, run the model, then read `calls`.
final class FakeAuthService: AuthService, @unchecked Sendable {
    var states: [AuthUser?] = []
    var error: Error?
    private(set) var calls: [String] = []
    /// Goes on after `states`, as the real one does, so signing out arrives there.
    var staysOpen = false
    private var listener: AsyncStream<AuthUser?>.Continuation?

    func stateChanges() -> AsyncStream<AuthUser?> {
        let states = states
        return AsyncStream { continuation in
            states.forEach { continuation.yield($0) }
            if staysOpen { listener = continuation } else { continuation.finish() }
        }
    }

    func signIn(email: String, password: String) async throws {
        calls.append("signIn \(email) \(password)")
        if let error { throw error }
    }

    func signInWithApple(idToken: String, nonce: String) async throws {
        calls.append("apple \(idToken) \(nonce)")
        if let error { throw error }
    }

    func signOut() {
        calls.append("signOut")
        listener?.yield(nil)
    }
}

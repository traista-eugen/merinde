#if DEBUG
import Foundation

/// A fake account for SwiftUI previews and sample mode (`SampleMode`): any email and password signs in.
/// Debug builds only.
final class PreviewAuthService: AuthService, @unchecked Sendable {
    static let user = AuthUser(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, email: "ana@example.com")

    private let lock = NSLock()
    private var current: AuthUser?
    private var listeners: [AsyncStream<AuthUser?>.Continuation] = []

    init(signedIn: Bool = true) {
        current = signedIn ? Self.user : nil
    }

    func stateChanges() -> AsyncStream<AuthUser?> {
        AsyncStream { continuation in
            lock.withLock {
                listeners.append(continuation)
                continuation.yield(current)
            }
        }
    }

    func signIn(email: String, password: String) async throws { change(to: Self.user) }

    func signUp(email: String, password: String) async throws -> SignUpOutcome {
        change(to: Self.user)
        return .signedIn
    }

    func signInWithApple(idToken: String, nonce: String) async throws { change(to: Self.user) }

    func signOut() async throws { change(to: nil) }

    private func change(to user: AuthUser?) {
        lock.withLock {
            current = user
            listeners.forEach { $0.yield(user) }
        }
    }
}
#endif

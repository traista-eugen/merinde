import Foundation
import Supabase

struct SupabaseAuthService: AuthService {
    private let client: SupabaseClient

    init(config: AppConfig) {
        client = SupabaseClient(
            supabaseURL: config.supabaseURL,
            supabaseKey: config.supabaseKey,
            // Opened offline with an expired token, the person stays signed in: the SDK hands over the
            // stored session at once and refreshes it later. If the refresh is refused, it signs them out.
            options: SupabaseClientOptions(auth: .init(emitLocalSessionAsInitialSession: true))
        )
    }

    func stateChanges() -> AsyncStream<AuthUser?> {
        // The SDK emits the stored session first, then every sign-in, refresh and sign-out.
        let changes = client.auth.authStateChanges
        return AsyncStream { continuation in
            let task = Task {
                for await (_, session) in changes {
                    continuation.yield(session.map { AuthUser(id: $0.user.id, email: $0.user.email) })
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func signIn(email: String, password: String) async throws {
        try await mapped { () -> Void in
            _ = try await client.auth.signIn(email: email, password: password)
        }
    }

    func signUp(email: String, password: String) async throws -> SignUpOutcome {
        let response = try await mapped { try await client.auth.signUp(email: email, password: password) }
        return response.session == nil ? .confirmationRequired : .signedIn
    }

    func signInWithApple(idToken: String, nonce: String) async throws {
        try await mapped { () -> Void in
            _ = try await client.auth.signInWithIdToken(
                credentials: OpenIDConnectCredentials(provider: .apple, idToken: idToken, nonce: nonce)
            )
        }
    }

    func signOut() async throws {
        do {
            try await client.auth.signOut()
        } catch _ where client.auth.currentSession == nil {
            // The SDK removes the stored session before it calls /logout, so the user is signed
            // out on this device even though revoking it on the server failed. Nothing to retry.
        }
    }

    /// Turns the refusals that need their own words into `AuthServiceError`; anything else passes through.
    private func mapped<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as AuthError {
            if case .api(_, let code, _, let response) = error,
               let refusal = AuthServiceError(status: response.statusCode, code: code.rawValue) { throw refusal }
            throw error
        }
    }
}

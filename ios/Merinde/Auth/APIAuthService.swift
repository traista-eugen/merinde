import Foundation

/// Accounts on our server ([accounts](../../../docs/backend.md#accounts)).
struct APIAuthService: AuthService {
    let client: APIClient

    func stateChanges() -> AsyncStream<AuthUser?> { client.session.users() }

    func signIn(email: String, password: String) async throws {
        begin(try await client.call(.post, "v1/auth/sign-in", body: SignInBody(email: email, password: password)))
    }

    func signInWithApple(idToken: String, nonce: String) async throws {
        begin(try await client.call(.post, "v1/auth/apple", body: AppleSignInBody(identity_token: idToken, nonce: nonce)))
    }

    func signOut() {
        guard let token = client.session.end() else { return }
        // Nobody has to wait for it. If it doesn't arrive, the token is still gone from this phone.
        Task { await client.endSession(token: token) }
    }

    private func begin(_ reply: SignInReply) {
        client.session.begin(Account(token: reply.token, userID: reply.user.id, email: reply.user.email))
    }
}

struct SignInBody: Encodable {
    let email: String
    let password: String
}

struct AppleSignInBody: Encodable {
    let identity_token: String
    let nonce: String
}

struct SignInReply: Decodable {
    struct User: Decodable {
        let id: UUID
        /// Nil when Apple gave none.
        let email: String?
    }

    let token: String
    let user: User
}

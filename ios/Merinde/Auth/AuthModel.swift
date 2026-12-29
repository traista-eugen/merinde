import Foundation
import Observation

/// Owns the signed-in state and the sign-in actions. Views read `state` and call the methods.
@MainActor
@Observable
final class AuthModel {
    private(set) var state: AuthState = .loading
    private(set) var isWorking = false
    private(set) var errorMessage: String?
    private(set) var infoMessage: String?
    /// The person tapped Sign out. Otherwise the session ended by itself, and what they haven't sent yet is kept
    /// for when they are back.
    private(set) var choseSignOut = false

    private let service: any AuthService

    init(service: any AuthService) {
        self.service = service
    }

    var user: AuthUser? {
        if case .signedIn(let user) = state { return user }
        return nil
    }

    /// Follows the backend's auth state until cancelled. Run it from `.task` on the root view.
    func listen() async {
        for await user in service.stateChanges() {
            if let user {
                choseSignOut = false
                infoMessage = nil
                state = .signedIn(user)
            } else {
                if self.user != nil, !choseSignOut { infoMessage = String(localized: "Your sign-in has ended. Sign in again.") }
                state = .signedOut
            }
        }
    }

    func signIn(email: String, password: String) async {
        await perform(.signIn) {
            try await self.service.signIn(email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
        }
    }

    func signInWithApple(idToken: String, nonce: String) async {
        await perform(.apple) {
            try await self.service.signInWithApple(idToken: idToken, nonce: nonce)
        }
    }

    func signOut() {
        choseSignOut = true
        clearMessages()
        service.signOut()
    }

    /// For failures that happen before the backend is called (the Apple sheet failing).
    func report(_ error: Error, action: AuthAction) {
        errorMessage = AuthFailure.message(for: error, action: action)
        infoMessage = nil
    }

    func clearMessages() {
        errorMessage = nil
        infoMessage = nil
    }

    private func perform(_ action: AuthAction, _ work: () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        clearMessages()
        defer { isWorking = false }
        do {
            try await work()
        } catch is CancellationError {
            // The view went away; nothing to tell anyone.
        } catch {
            report(error, action: action)
        }
    }
}

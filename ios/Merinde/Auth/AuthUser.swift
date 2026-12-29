import Foundation

/// The signed-in person, reduced to what the app needs. Keeps the backend SDK out of the UI.
struct AuthUser: Equatable, Sendable {
    let id: UUID
    let email: String?

    /// One letter for the account button: the first letter of the email, or "?".
    var initials: String {
        guard let first = email?.trimmingCharacters(in: .whitespaces).first else { return "?" }
        return String(first).uppercased()
    }
}

enum AuthState: Equatable {
    /// Waiting for the stored session to be read.
    case loading
    case signedOut
    case signedIn(AuthUser)
}

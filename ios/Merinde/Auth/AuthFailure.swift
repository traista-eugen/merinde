import Foundation

enum AuthAction {
    case signIn, signUp, apple, signOut
}

/// What the backend's answer means for the person, when it isn't just "wrong email or password".
enum AuthServiceError: Error, Equatable {
    /// The server failed or is refusing everyone for now; nothing the person typed is wrong.
    case unavailable
    case emailNotConfirmed

    /// Nil when the answer is about what the person typed. Codes are Supabase Auth's.
    init?(status: Int, code: String) {
        if code == "email_not_confirmed" {
            self = .emailNotConfirmed
        } else if status >= 500 || status == 429 {
            self = .unavailable
        } else {
            return nil
        }
    }
}

/// Turns any error into one short, honest line. Raw SDK errors never reach the screen.
enum AuthFailure {
    static func message(for error: Error, action: AuthAction) -> String {
        if let urlError = error as? URLError, offlineCodes.contains(urlError.code) {
            return String(localized: "Needs internet. Check your connection and try again.")
        }
        switch error as? AuthServiceError {
        case .unavailable:
            return String(localized: "Merinde isn't available right now. Try again in a moment.")
        case .emailNotConfirmed:
            return String(localized: "Confirm your email first: open the link we sent you, then sign in.")
        case nil:
            break
        }
        switch action {
        case .signIn: return String(localized: "Couldn't sign in. Check your email and password.")
        case .signUp: return String(localized: "Couldn't create the account. Try a different email or a longer password.")
        case .apple: return String(localized: "Couldn't sign in with Apple. Try again.")
        case .signOut: return String(localized: "Couldn't sign out. Try again.")
        }
    }

    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dataNotAllowed,
    ]
}

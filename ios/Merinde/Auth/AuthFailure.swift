import Foundation

enum AuthAction {
    case signIn, signUp, apple, signOut
}

/// Turns any error into one short, honest line. Raw SDK errors never reach the screen.
enum AuthFailure {
    static func message(for error: Error, action: AuthAction) -> String {
        if let urlError = error as? URLError, offlineCodes.contains(urlError.code) {
            return String(localized: "Needs internet. Check your connection and try again.")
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

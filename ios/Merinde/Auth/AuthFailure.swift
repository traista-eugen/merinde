import Foundation

enum AuthAction {
    case signIn, apple
}

/// Turns any error into one short, honest line. Raw errors never reach the screen.
enum AuthFailure {
    static func message(for error: Error, action: AuthAction) -> String {
        switch error {
        case let error as URLError where offlineCodes.contains(error.code):
            return String(localized: "Needs internet. Check your connection and try again.")
        case APIError.refused(.emailNotConfirmed):
            return String(localized: "Confirm your email first: open the link we sent you, then sign in.")
        case APIError.refused(.signUpClosed):
            return String(localized: "This Apple account isn't linked to Merinde, and new accounts are closed for now.")
        case APIError.later(.tooManyAttempts?, let wait):
            let minutes = max(1, Int((Double(wait?.components.seconds ?? 60) / 60).rounded(.up)))
            return String(localized: "Too many attempts. Try again in \(Amount.minutes(minutes)).")
        case APIError.later, APIError.unreadable:
            return String(localized: "Merinde isn't available right now. Try again in a moment.")
        default: break
        }
        switch action {
        case .signIn: return String(localized: "Couldn't sign in. Check your email and password.")
        case .apple: return String(localized: "Couldn't sign in with Apple. Try again.")
        }
    }

    static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dataNotAllowed,
    ]
}

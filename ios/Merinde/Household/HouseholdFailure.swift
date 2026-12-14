import Foundation

enum HouseholdAction {
    case load, create, join, invite
}

/// Turns any error into one short, honest line. Raw SDK errors never reach the screen.
enum HouseholdFailure {
    static func message(for error: Error, action: HouseholdAction) -> String {
        if let urlError = error as? URLError, AuthFailure.offlineCodes.contains(urlError.code) {
            return String(localized: "Needs internet. Check your connection and try again.")
        }
        switch error as? HouseholdError {
        case .alreadyInHousehold:
            return String(localized: "You already belong to a household.")
        case .invalidInvite:
            return String(localized: "That code isn't valid, was used up or has expired. Ask for a new one.")
        case .notAllowed:
            return String(localized: "Only the household owner can do that.")
        case nil:
            break
        }
        switch action {
        case .load: return String(localized: "Couldn't load your household. Try again.")
        case .create: return String(localized: "Couldn't create the household. Try again.")
        case .join: return String(localized: "Couldn't join the household. Try again.")
        case .invite: return String(localized: "Couldn't make an invite code. Try again.")
        }
    }
}

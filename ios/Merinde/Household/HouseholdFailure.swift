import Foundation

enum HouseholdAction {
    case load, create, join, invite, needs, name, mealTimes, portion
}

/// Turns any error into one short, honest line. Raw errors never reach the screen.
enum HouseholdFailure {
    static func message(for error: Error, action: HouseholdAction) -> String {
        // The same line for every cause, offline too: what matters is that an allergy isn't stored.
        if action == .needs {
            return String(localized: "Your last change to diets and allergies wasn't saved. Try again.")
        }
        if let urlError = error as? URLError, AuthFailure.offlineCodes.contains(urlError.code) {
            return String(localized: "Needs internet. Check your connection and try again.")
        }
        switch error as? APIError {
        case .refused(.alreadyInHousehold):
            return String(localized: "You already belong to a household.")
        case .refused(.invalidInvite):
            return String(localized: "That code isn't valid, was used up or has expired. Ask for a new one.")
        case .refused(.ownerOnly):
            return String(localized: "Only the household owner can do that.")
        default:
            break
        }
        switch action {
        case .load: return String(localized: "Couldn't load your household. Try again.")
        case .create: return String(localized: "Couldn't create the household. Try again.")
        case .join: return String(localized: "Couldn't join the household. Try again.")
        case .name: return String(localized: "Your name wasn't saved. Try again.")
        case .mealTimes: return String(localized: "The meal times weren't saved. Try again.")
        case .portion: return String(localized: "The portion wasn't saved. Try again.")
        case .invite, .needs: return String(localized: "Couldn't make an invite code. Try again.")
        }
    }
}

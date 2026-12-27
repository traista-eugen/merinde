import Foundation

/// What the app needs from the backend for recipes. `SupabaseRecipeService` is the real one;
/// tests use a fake.
protocol RecipeService: Sendable {
    /// The household's recipes, each with its variants and their current versions.
    func recipes() async throws -> [Recipe]
    /// Writes a recipe and saves it as "Original", version 1, unless it conflicts with an allergy.
    /// Nothing is saved when it throws, so it is safe to try again.
    func generate(_ request: RecipeRequest, today: Day, language: String) async throws -> GeneratedRecipe
    func delete(recipe id: UUID) async throws
    func pantrySummary(today: Day) async throws -> PantrySummary
}

/// Why a recipe couldn't be written, in terms the screen can explain.
enum RecipeFailure: Error, Equatable {
    case offline
    /// The connection dropped, or the answer took too long.
    case interrupted
    /// The backend couldn't get a recipe written, or couldn't save it.
    case unavailable
    /// The model's answer didn't fit the recipe format.
    case unusableAnswer
    /// The backend refused the request itself.
    case refused
    case signedOut

    init(_ error: Error) {
        switch error {
        case let failure as RecipeFailure:
            self = failure
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed: self = .offline
            case .cannotFindHost, .cannotConnectToHost: self = .unavailable
            default: self = .interrupted
            }
        default:
            self = .unavailable
        }
    }

    /// From an edge function's HTTP status and its `{ "error": code }` body.
    init(status: Int, code: String?) {
        switch (status, code) {
        case (_, "invalid_output"): self = .unusableAnswer
        case (_, "timeout"), (504, _): self = .interrupted
        case (400, _): self = .refused
        case (401, _), (403, _): self = .signedOut
        default: self = .unavailable
        }
    }

    var title: String {
        switch self {
        case .unusableAnswer: String(localized: "That didn't come out right")
        default: String(localized: "Couldn't write this recipe")
        }
    }

    var explanation: String {
        switch self {
        case .offline: String(localized: "Needs internet. Check your connection and try again.")
        case .interrupted: String(localized: "The connection dropped before it was finished.")
        case .unavailable: String(localized: "Merinde can't write recipes right now. Try again in a moment.")
        case .unusableAnswer: String(localized: "Merinde couldn't read the recipe it got back.")
        case .refused: String(localized: "Merinde couldn't use this request. Edit it and try again.")
        case .signedOut: String(localized: "Your sign-in or household has changed. Sign out and in again.")
        }
    }
}

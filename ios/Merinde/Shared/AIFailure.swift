import Foundation

/// Why an AI function gave no usable answer, in terms a screen can explain.
enum AIFailure: Error, Equatable {
    case offline
    /// The connection dropped, or the answer took too long.
    case interrupted
    /// The backend couldn't get an answer, or couldn't save it.
    case unavailable
    /// The model's answer didn't fit the format.
    case unusableAnswer
    /// The backend refused the request itself.
    case refused
    case signedOut
    /// Someone else changed the same thing since it was shown.
    case changed

    init(_ error: Error) {
        switch error {
        case let failure as AIFailure:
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
        case (409, "changed"): self = .changed
        case (400, _): self = .refused
        case (401, _), (403, _): self = .signedOut
        default: self = .unavailable
        }
    }
}

/// The body of an edge function's refusal.
struct FunctionErrorBody: Decodable {
    let error: String
}

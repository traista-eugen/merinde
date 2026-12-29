import Foundation

/// Why the AI gave no usable answer, in terms a screen can explain.
enum AIFailure: Error, Equatable {
    case offline
    /// The connection dropped, or the answer took too long. It may have been saved: the same `AICall` finds out.
    case interrupted
    /// The server couldn't get an answer, or couldn't save it.
    case unavailable
    /// The household has too many requests running.
    case busy
    /// The model's answer didn't fit the format.
    case unusableAnswer
    /// The server or the model refused the request itself.
    case refused
    case signedOut
    /// Someone else changed or deleted the same thing since it was shown.
    case changed

    init(_ error: Error) {
        switch error {
        case let failure as AIFailure: self = failure
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed: self = .offline
            case .cannotFindHost, .cannotConnectToHost: self = .unavailable
            default: self = .interrupted
            }
        case let error as APIError:
            switch error {
            case .signedOut, .noHousehold: self = .signedOut
            case .refused(.changed), .refused(.gone): self = .changed
            // Someone else's stop, or an id that can't be used any more.
            case .refused(.stopped): self = .unavailable
            case .refused, .tooLarge: self = .refused
            case .later(.aiBusy, _): self = .busy
            case .later(.invalidOutput, _), .unreadable: self = .unusableAnswer
            case .later(.timeout, _): self = .interrupted
            case .later: self = .unavailable
            }
        default: self = .unavailable
        }
    }

    /// Nobody knows whether it was saved: the answer got lost, or came and couldn't be read.
    var mayHaveSaved: Bool { self == .interrupted || self == .unusableAnswer }

    /// The same words on every screen.
    static var busyExplanation: String {
        String(localized: "Merinde is still working on two other requests from your household. Try again in a moment.")
    }
}

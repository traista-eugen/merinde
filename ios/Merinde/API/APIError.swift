import Foundation

/// An answer from the server that isn't a success ([errors](../../../docs/backend.md#errors)). Having no answer
/// at all stays a `URLError`.
///
/// Only `refused` is final. After anything else, what wasn't saved is kept and sent again.
enum APIError: Error, Equatable {
    /// Nobody is signed in, or the session has ended.
    case signedOut
    case noHousehold
    /// The server understood, and won't do it now or later.
    case refused(Code)
    /// Too much in one request: send less at once.
    case tooLarge
    /// It may work later. With a code when the server gave one, and the time it asks for.
    case later(Code?, after: Duration? = nil)
    /// It may have worked, but the answer makes no sense to this app.
    case unreadable

    /// Never changes its meaning, so the app decides by it.
    struct Code: RawRepresentable, Hashable, Sendable {
        let rawValue: String
        /// What it is about, such as the receipt that is saved already. Not part of which code it is.
        private(set) var about: UUID?

        init(rawValue: String) { self.rawValue = rawValue }

        init(rawValue: String, about: UUID?) { (self.rawValue, self.about) = (rawValue, about) }

        static func == (a: Code, b: Code) -> Bool { a.rawValue == b.rawValue }
        func hash(into hasher: inout Hasher) { hasher.combine(rawValue) }

        static let wrongCredentials = Code(rawValue: "wrong_credentials")
        static let appleRefused = Code(rawValue: "apple_refused")
        static let emailNotConfirmed = Code(rawValue: "email_not_confirmed")
        static let signUpClosed = Code(rawValue: "sign_up_closed")
        static let tooManyAttempts = Code(rawValue: "too_many_attempts")
        static let gone = Code(rawValue: "gone")
        static let changed = Code(rawValue: "changed")
        static let alreadyInHousehold = Code(rawValue: "already_in_household")
        static let ownerOnly = Code(rawValue: "owner_only")
        static let invalidInvite = Code(rawValue: "invalid_invite")
        static let lastVariant = Code(rawValue: "last_variant")
        static let textTooLong = Code(rawValue: "text_too_long")
        static let aiRefused = Code(rawValue: "ai_refused")
        static let aiBusy = Code(rawValue: "ai_busy")
        static let invalidOutput = Code(rawValue: "invalid_output")
        static let stopped = Code(rawValue: "stopped")
        static let timeout = Code(rawValue: "timeout")
        static let noSpace = Code(rawValue: "no_space")
        static let goalTooLow = Code(rawValue: "goal_too_low")
        static let receiptExists = Code(rawValue: "receipt_exists")
        static let unknownProduct = Code(rawValue: "unknown_product")
    }

    private struct Body: Decodable {
        struct Problem: Decodable {
            let code: String
            let id: String?
        }
        let error: Problem
    }

    init(status: Int, body: Data, retryAfter: String? = nil) {
        let code = (try? JSONDecoder().decode(Body.self, from: body))
            .map { Code(rawValue: $0.error.code, about: $0.error.id.flatMap(UUID.init)) }
        switch (status, code?.rawValue) {
        case (413, _): self = .tooLarge
        case (401, "not_signed_in"): self = .signedOut
        case (403, "no_household"): self = .noHousehold
        // Without one of our codes it comes from something in between, such as a hotel's network. That is no
        // reason to give up on what the person wants to save.
        case (400, _?), (401, _?), (403, _?), (404, _?), (409, _?): self = .refused(code!)
        default: self = .later(code, after: retryAfter.flatMap(Int.init).map { .seconds($0) })
        }
    }
}

extension Error {
    /// The server will never do this, so there is no use in sending it again.
    var isRefusal: Bool { if case .refused = self as? APIError { true } else { false } }

    func isRefusal(_ code: APIError.Code) -> Bool { self as? APIError == .refused(code) }
}

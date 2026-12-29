import Foundation

/// One request to the AI. Made when the person taps, and kept until there is an answer: the server makes it only
/// once, however often it is asked for under this id. It needs the same body each time, so what depends on the
/// moment is kept here too.
struct AICall: Equatable, Sendable {
    let id: UUID
    let today: Day
    let language: String

    init(id: UUID = UUID(), today: Day = Day(), language: String = AppLocale.language) {
        (self.id, self.today, self.language) = (id, today, language)
    }
}

extension APIClient {
    /// Asks the AI ([addresses](../../../docs/api.md#ai)). Asks again by itself when the answer gets lost, for
    /// instance because the phone was locked: the work goes on at the server.
    func ask<Answer: Decodable>(
        _ path: String, _ call: AICall, _ body: any Encodable, pauses: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]
    ) async throws -> Answer {
        var pauses = pauses[...], isFirst = true
        while true {
            do {
                return try await self.call(.post, path, body: AIBody(call: call, body: body), wait: Self.aiWait)
            } catch let error where Self.isLost(error) {
                if isFirst, AIFailure(error) == .offline { throw error }
                // From now on nobody knows whether it was saved.
                isFirst = false
                guard let pause = pauses.popFirst() else { throw AIFailure.interrupted }
                try await Task.sleep(for: pause)
            }
        }
    }

    /// Nothing came back from our server.
    private static func isLost(_ error: Error) -> Bool {
        // A proxy in front of it may say when to come back.
        if case .later(nil, _) = error as? APIError { return true }
        return error is URLError
    }

    /// False when it was done already, and is saved.
    func stop(_ call: AICall) async throws -> Bool {
        struct Reply: Decodable { let stopped: Bool }
        let reply: Reply = try await self.call(.delete, "v1/ai/requests/\(call.id)")
        return reply.stopped
    }
}

private struct AIBody: Encodable {
    let call: AICall
    let body: any Encodable

    private enum CodingKeys: CodingKey { case request_id, today, locale }

    func encode(to encoder: Encoder) throws {
        try body.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(call.id, forKey: .request_id)
        try container.encode(call.today, forKey: .today)
        try container.encode(call.language, forKey: .locale)
    }
}

/// A service that asks the AI.
protocol AIService: Sendable {
    /// Nothing of the call is saved any more. False when it was done already, and is saved.
    func stop(_ call: AICall) async throws -> Bool
}

extension AIService {
    /// After Stop, or when nobody waits for the answer any more. True when it was saved all the same, or nobody knows.
    func giveUp(_ call: AICall) async -> Bool { await (try? stop(call)) != true }
}

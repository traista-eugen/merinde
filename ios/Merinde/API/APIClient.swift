import Foundation

/// Talks to the server ([addresses](../../../docs/api.md)). One for the whole app, so everything shares the
/// signed-in session.
struct APIClient: Sendable {
    enum Method: String { case get = "GET", post = "POST", put = "PUT", patch = "PATCH", delete = "DELETE" }

    /// The server gives up after 20 seconds.
    static let wait: TimeInterval = 30
    /// Requests that wait for the AI get an answer within 165 seconds.
    static let aiWait: TimeInterval = 180
    /// A photo has 2 minutes to arrive.
    static let photoWait: TimeInterval = 150

    let server: URL
    let session: Session
    private let urls: URLSession

    init(server: URL, session: Session, configuration: URLSessionConfiguration = .ephemeral) {
        self.server = server
        self.session = session
        // The app keeps what it needs itself, and a list must never come from a cache.
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        urls = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// Sends a request and reads its answer.
    func call<Answer: Decodable>(
        _ method: Method, _ path: String, query: [URLQueryItem] = [], body: (any Encodable)? = nil, wait: TimeInterval = Self.wait,
        as type: Answer.Type = Answer.self
    ) async throws -> Answer {
        try Self.read(type, from: try await answer(to: request(method, path, query: query, body: body, wait: wait)).0)
    }

    /// Sends a JPEG as it is.
    func send<Answer: Decodable>(_ jpeg: Data, to path: String, query: [URLQueryItem], as type: Answer.Type = Answer.self) async throws -> Answer {
        var request = try request(.post, path, query: query, wait: Self.photoWait)
        request.httpBody = jpeg
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        return try Self.read(type, from: try await answer(to: request).0)
    }

    /// Reads an answer that isn't JSON, of this type.
    func data(_ path: String, query: [URLQueryItem] = [], type: String) async throws -> Data {
        var request = try request(.get, path, query: query, wait: Self.wait)
        request.setValue(type, forHTTPHeaderField: "Accept")
        let (data, response) = try await answer(to: request)
        // A hotel's sign-in page looks like a success too.
        guard response.mimeType == type else { throw APIError.unreadable }
        return data
    }

    private static func read<Answer: Decodable>(_ type: Answer.Type, from data: Data) throws -> Answer {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw APIError.unreadable
        }
    }

    /// Sends a request whose answer is empty.
    func run(_ method: Method, _ path: String, query: [URLQueryItem] = [], body: (any Encodable)? = nil) async throws {
        let (_, response) = try await answer(to: request(method, path, query: query, body: body, wait: Self.wait))
        // Anything else that looks like a success didn't come from our server.
        guard response.statusCode == 204 else { throw APIError.unreadable }
    }

    /// Opens an answer that goes on. It ends with an error after `silence` seconds without a byte.
    func open(_ path: String, silence: TimeInterval) async throws -> URLSession.AsyncBytes {
        var request = try request(.get, path, wait: silence)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await noticing { try await urls.bytes(for: request) }
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            var body = Data()
            for try await byte in bytes.prefix(10_000) { body.append(byte) }
            throw problem(response, body, for: request)
        }
        return bytes
    }

    /// Tells the server that a token isn't used any more. Best effort.
    func endSession(token: String) async {
        guard var request = try? request(.post, "v1/auth/sign-out", wait: Self.wait) else { return }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        _ = try? await urls.data(for: request)
    }

    // MARK: Making requests

    private func request(
        _ method: Method, _ path: String, query: [URLQueryItem] = [], body: (any Encodable)? = nil, wait: TimeInterval
    ) throws -> URLRequest {
        var url = server.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, timeoutInterval: wait)
        request.httpMethod = method.rawValue
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token = session.token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func answer(to request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await noticing { try await urls.data(for: request) }
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            throw problem(response, data, for: request)
        }
        return (data, response)
    }

    private func noticing<T>(_ send: () async throws -> T) async throws -> T {
        do {
            return try await send()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }

    private func problem(_ response: URLResponse, _ body: Data, for request: URLRequest) -> APIError {
        guard let response = response as? HTTPURLResponse else { return .unreadable }
        let problem = APIError(status: response.statusCode, body: body, retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
        if problem == .signedOut, let used = request.value(forHTTPHeaderField: "Authorization") {
            // Only when it is about the session of now: this answer may be late.
            session.end(token: String(used.dropFirst("Bearer ".count)))
        }
        // Who asks for the household itself finds out from the answer.
        if problem == .noHousehold, request.url?.path().hasSuffix("/v1/household") != true { session.onNoHousehold?() }
        return problem
    }

    // MARK: JSON

    /// Times go out with milliseconds: the server takes the time between two of them.
    private static let time = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(time))
        }
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = (try? time.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text)) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a time")
        }
        return decoder
    }()
}

/// The server never sends one, and the token mustn't follow to somewhere else.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}

import XCTest
@testable import Merinde

/// Answers the app's requests in place of the server, and remembers them.
final class FakeServer: @unchecked Sendable {
    struct Request {
        let method: String
        let path: String
        let query: String?
        let token: String?
        let body: Data
        let wait: TimeInterval

        var json: NSDictionary { (try? JSONSerialization.jsonObject(with: body)) as? NSDictionary ?? [:] }
        var line: String { "\(method) \(path)" }
    }

    enum Reply {
        case json(Int, String, [String: String] = [:])
        case failure(URLError.Code)
        /// Sends the parts and leaves the answer open, or ends it.
        case stream([String], ends: Bool)
    }

    static let address = URL(string: "https://server.test")!

    /// What to answer, in order; the last one repeats.
    var replies: [Reply] = [.json(204, "")]
    private(set) var requests: [Request] = []
    /// Runs while an answer is on its way.
    var meanwhile: (() -> Void)?
    let session: Session
    let store: FakeAccountStore
    private(set) var client: APIClient!

    private let lock = NSLock()
    private let id = UUID().uuidString

    init(address: URL = FakeServer.address, account: Account? = Account(token: "token-1", userID: FakeHouseholdService.me, email: "ana@example.test")) {
        store = FakeAccountStore(account)
        session = Session(store: store)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        configuration.httpAdditionalHeaders = [Stub.header: id]
        client = APIClient(server: address, session: session, configuration: configuration)
        Stub.lock.withLock { Stub.servers[id] = self }
    }

    fileprivate func answer(_ request: Request) -> Reply {
        meanwhile?()
        return lock.withLock {
            requests.append(request)
            return replies.count > 1 ? replies.removeFirst() : replies[0]
        }
    }

    fileprivate final class Stub: URLProtocol, @unchecked Sendable {
        static let header = "X-Fake-Server"
        static let lock = NSLock()
        nonisolated(unsafe) static var servers: [String: FakeServer] = [:]

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            let server = Self.lock.withLock { Self.servers[request.value(forHTTPHeaderField: Self.header) ?? ""]! }
            var body = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
            }
            let reply = server.answer(Request(
                method: request.httpMethod ?? "", path: request.url!.path(), query: request.url!.query(),
                token: request.value(forHTTPHeaderField: "Authorization"), body: body, wait: request.timeoutInterval))
            switch reply {
            case .failure(let code): client?.urlProtocol(self, didFailWithError: URLError(code))
            case .json(let status, let text, let headers):
                respond(status, headers)
                client?.urlProtocol(self, didLoad: Data(text.utf8))
                client?.urlProtocolDidFinishLoading(self)
            case .stream(let parts, let ends):
                respond(200, ["Content-Type": "text/event-stream"])
                for part in parts { client?.urlProtocol(self, didLoad: Data(part.utf8)) }
                if ends { client?.urlProtocolDidFinishLoading(self) }
            }
        }

        private func respond(_ status: Int, _ headers: [String: String]) {
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
    }
}

final class FakeAccountStore: AccountStore, @unchecked Sendable {
    var account: Account?
    /// How often reading fails first, as before the phone is unlocked.
    var failures = 0

    init(_ account: Account? = nil) { self.account = account }

    func read() throws -> Account? {
        if failures > 0 {
            failures -= 1
            throw URLError(.userAuthenticationRequired)
        }
        return account
    }

    func write(_ account: Account?) { self.account = account }
}

extension FakeServer.Reply {
    /// A refusal as the server writes it.
    static func problem(_ status: Int, _ code: String, _ headers: [String: String] = [:]) -> Self {
        .json(status, #"{"error": {"code": "\#(code)", "message": "For the log."}}"#, headers)
    }
}

/// The error an async call throws, or nil.
func thrown(by work: () async throws -> Void) async -> Error? {
    do {
        try await work()
        return nil
    } catch {
        return error
    }
}

@MainActor
func until(_ condition: () -> Bool) async {
    for _ in 0..<10_000 where !condition() { await Task.yield() }
    XCTAssertTrue(condition())
}

/// Counts from closures that may run anywhere.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count = 0

    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// Keeps whoever waits until it opens, also when their task was cancelled.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            let goesOn = lock.withLock {
                if !isOpen { waiting.append(continuation) }
                return isOpen
            }
            if goesOn { continuation.resume() }
        }
    }

    func open() {
        let all = lock.withLock { isOpen = true; defer { waiting = [] }; return waiting }
        all.forEach { $0.resume() }
    }
}

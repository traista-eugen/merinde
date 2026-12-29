import XCTest
@testable import Merinde

final class APIClientTests: XCTestCase {
    private struct Thing: Codable, Equatable { let name: String }

    private func problem(_ reply: FakeServer.Reply, from server: FakeServer = FakeServer()) async -> APIError? {
        server.replies = [reply]
        return await thrown { let _: Thing = try await server.client.call(.get, "v1/pantry") } as? APIError
    }

    func testWhatARequestLooksLike() async throws {
        let server = FakeServer()
        server.replies = [.json(200, #"{"name": "Ana", "new": 1}"#)]
        let answer: Thing = try await server.client.call(
            .post, "v1/plan", query: [URLQueryItem(name: "from", value: "2026-10-30")], body: Thing(name: "Pie"))
        XCTAssertEqual(answer, Thing(name: "Ana"))
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.line, "POST /v1/plan")
        XCTAssertEqual(request.query, "from=2026-10-30")
        XCTAssertEqual(request.token, "Bearer token-1")
        XCTAssertEqual(request.json, ["name": "Pie"])
        XCTAssertEqual(request.wait, APIClient.wait)
    }

    func testWhatEachAnswerMeans() async {
        let answers: [(FakeServer.Reply, APIError)] = [
            (.problem(400, "invalid_request"), .refused(.init(rawValue: "invalid_request"))),
            (.problem(401, "wrong_credentials"), .refused(.wrongCredentials)),
            (.problem(403, "no_household"), .noHousehold),
            (.problem(404, "gone"), .refused(.gone)),
            (.problem(409, "changed"), .refused(.changed)),
            (.problem(413, "too_large"), .tooLarge),
            (.json(413, "nginx"), .tooLarge),
            (.problem(429, "ai_busy", ["Retry-After": "7"]), .later(.aiBusy, after: .seconds(7))),
            (.problem(500, "internal"), .later(.init(rawValue: "internal"))),
            (.problem(502, "invalid_output"), .later(.invalidOutput)),
            (.problem(503, "unavailable", ["Retry-After": "5"]), .later(.init(rawValue: "unavailable"), after: .seconds(5))),
            (.json(503, "<html>"), .later(nil)),
            (.json(200, "<html>Welcome to the hotel</html>"), .unreadable),
        ]
        for (reply, expected) in answers {
            let error = await problem(reply)
            XCTAssertEqual(error, expected)
        }
    }

    func testARefusalWithoutOurCodeIsNotFinal() async {
        for status in [400, 401, 403, 404, 409] {
            let server = FakeServer()
            let error = await problem(.json(status, "<html>Sign in to the hotel's network</html>"), from: server)
            XCTAssertEqual(error, .later(nil), "\(status)")
            XCTAssertNotNil(server.session.token, "Someone else's 401 signs nobody out")
        }
    }

    func testNoAnswerStaysAURLError() async {
        let server = FakeServer()
        server.replies = [.failure(.notConnectedToInternet)]
        let error = await thrown { try await server.client.run(.delete, "v1/pantry/1") }
        XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
    }

    func testOnlyAnEmptyAnswerIsASuccessWithoutABody() async {
        let server = FakeServer()
        server.replies = [.json(200, "<html>")]
        let error = await thrown { try await server.client.run(.delete, "v1/pantry/1") }
        XCTAssertEqual(error as? APIError, .unreadable)
        server.replies = [.json(204, "")]
        let none = await thrown { try await server.client.run(.delete, "v1/pantry/1") }
        XCTAssertNil(none)
    }

    func testRedirectsAreNotFollowed() async {
        let error = await problem(.json(302, "", ["Location": "https://elsewhere.test"]))
        XCTAssertEqual(error, .later(nil))
    }

    func testTimesHaveMilliseconds() throws {
        struct Stamp: Codable { let at: Date }
        let date = Date(timeIntervalSince1970: 1_800_000_000.125)
        let text = String(decoding: try APIClient.encoder.encode(Stamp(at: date)), as: UTF8.self)
        XCTAssertEqual(text, #"{"at":"2027-01-15T08:00:00.125Z"}"#)
        for form in ["2026-12-28T10:00:00.000Z", "2026-12-28T10:00:00Z", "2026-12-28T12:00:00.000+02:00"] {
            let read = try APIClient.decoder.decode(Stamp.self, from: Data(#"{"at":"\#(form)"}"#.utf8))
            XCTAssertEqual(read.at.timeIntervalSince1970, 1_798_452_000, accuracy: 0.001, form)
        }
    }

    // MARK: The session

    func testAnEndedSessionSignsOut() async {
        let server = FakeServer()
        let error = await problem(.problem(401, "not_signed_in"), from: server)
        XCTAssertEqual(error, .signedOut)
        XCTAssertNil(server.session.token)
        XCTAssertNil(server.store.account)
    }

    func testALateAnswerAboutAnOldTokenSignsNobodyOut() async {
        let server = FakeServer()
        server.meanwhile = { [session = server.session] in session.begin(Account(token: "token-2", userID: UUID(), email: nil)) }
        let error = await problem(.problem(401, "not_signed_in"), from: server)
        XCTAssertEqual(server.requests.map(\.token), ["Bearer token-1"])
        XCTAssertEqual(error, .signedOut)
        XCTAssertEqual(server.session.token, "token-2")
        XCTAssertEqual(server.store.account?.token, "token-2")
    }

    func testSigningInKeepsTheAccount() async throws {
        let server = FakeServer(account: nil), user = UUID()
        server.replies = [.json(200, #"{"token": "new", "user": {"id": "\#(user)", "email": null}}"#)]
        try await APIAuthService(client: server.client).signIn(email: "ana@example.test", password: "secret123")
        XCTAssertEqual(server.requests.first?.line, "POST /v1/auth/sign-in")
        XCTAssertEqual(server.requests.first?.json, ["email": "ana@example.test", "password": "secret123"])
        XCTAssertNil(server.requests.first?.token)
        XCTAssertEqual(server.store.account, Account(token: "new", userID: user, email: nil))
        XCTAssertEqual(Session(store: server.store).userID, user, "Also after a restart")
    }

    func testAppleGetsTheRawNonce() async throws {
        let server = FakeServer(account: nil)
        server.replies = [.json(200, #"{"token": "new", "user": {"id": "\#(UUID())", "email": "a@b.test"}}"#)]
        try await APIAuthService(client: server.client).signInWithApple(idToken: "apple", nonce: "raw")
        XCTAssertEqual(server.requests.first?.line, "POST /v1/auth/apple")
        XCTAssertEqual(server.requests.first?.json, ["identity_token": "apple", "nonce": "raw"])
    }

    func testSigningOutWorksAtOnceWithoutInternet() async throws {
        let server = FakeServer()
        server.replies = [.failure(.notConnectedToInternet)]
        APIAuthService(client: server.client).signOut()
        XCTAssertNil(server.session.token)
        XCTAssertNil(server.store.account)
        for _ in 0..<200 where server.requests.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(server.requests.first?.line, "POST /v1/auth/sign-out")
        XCTAssertEqual(server.requests.first?.token, "Bearer token-1", "The server is told which one")
    }

    func testTheStreamStartsWithWhoIsSignedIn() async {
        let server = FakeServer()
        var users = server.session.users().makeAsyncIterator()
        let first = await users.next()
        XCTAssertEqual(first??.id, FakeHouseholdService.me)
        server.session.end()
        let second = await users.next()
        XCTAssertEqual(second, .some(nil))
    }

    func testAKeychainThatIsStillClosedSignsNobodyOut() async {
        let store = FakeAccountStore(Account(token: "token-1", userID: FakeHouseholdService.me, email: nil))
        store.failures = 2
        var users = Session(store: store).users().makeAsyncIterator()
        let first = await users.next()
        XCTAssertEqual(first??.id, FakeHouseholdService.me)
    }
}

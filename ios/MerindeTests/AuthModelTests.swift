import XCTest
@testable import Merinde

@MainActor
final class AuthModelTests: XCTestCase {
    private let ana = AuthUser(id: UUID(), email: "ana@example.com")

    private func makeModel(_ fake: FakeAuthService = FakeAuthService()) -> (AuthModel, FakeAuthService) {
        (AuthModel(service: fake), fake)
    }

    func testStartsLoading() {
        XCTAssertEqual(makeModel().0.state, .loading)
    }

    func testStoredSessionSignsIn() async {
        let (model, fake) = makeModel()
        fake.states = [ana]
        await model.listen()
        XCTAssertEqual(model.state, .signedIn(ana))
        XCTAssertEqual(model.user, ana)
    }

    func testNoSessionIsSignedOut() async {
        let (model, fake) = makeModel()
        fake.states = [nil]
        await model.listen()
        XCTAssertEqual(model.state, .signedOut)
        XCTAssertNil(model.user)
    }

    func testSignOutEventFollowsSignIn() async {
        let (model, fake) = makeModel()
        fake.states = [ana, nil]
        await model.listen()
        XCTAssertEqual(model.state, .signedOut)
    }

    func testSignInTrimsTheEmail() async {
        let (model, fake) = makeModel()
        await model.signIn(email: "  ana@example.com \n", password: "secret123")
        XCTAssertEqual(fake.calls, ["signIn ana@example.com secret123"])
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isWorking)
    }

    func testFailedSignInShowsOneLineAndStopsWorking() async {
        let (model, fake) = makeModel()
        fake.error = NSError(domain: "test", code: 1)
        await model.signIn(email: "ana@example.com", password: "wrong")
        XCTAssertEqual(model.errorMessage, AuthFailure.message(for: fake.error!, action: .signIn))
        XCTAssertFalse(model.isWorking)
    }

    func testOfflineFailureSaysNeedsInternet() async {
        let (model, fake) = makeModel()
        fake.error = URLError(.notConnectedToInternet)
        await model.signIn(email: "ana@example.com", password: "secret123")
        XCTAssertEqual(model.errorMessage, String(localized: "Needs internet. Check your connection and try again."))
    }

    func testServerTroubleDoesNotBlameTheEmailOrPassword() async {
        let (model, fake) = makeModel()
        fake.error = APIError.later(nil)
        await model.signIn(email: "ana@example.com", password: "secret123")
        XCTAssertEqual(model.errorMessage, String(localized: "Merinde isn't available right now. Try again in a moment."))
    }

    func testWhatTheServersRefusalsMean() {
        func text(_ error: APIError, _ action: AuthAction = .signIn) -> String { AuthFailure.message(for: error, action: action) }
        XCTAssertEqual(text(.refused(.wrongCredentials)), String(localized: "Couldn't sign in. Check your email and password."))
        XCTAssertEqual(text(.refused(.emailNotConfirmed)), String(localized: "Confirm your email first: open the link we sent you, then sign in."))
        XCTAssertTrue(text(.refused(.signUpClosed), .apple).contains("new accounts are closed"))
        XCTAssertEqual(text(.refused(.appleRefused), .apple), String(localized: "Couldn't sign in with Apple. Try again."))
        XCTAssertEqual(text(.later(.tooManyAttempts, after: .seconds(330))), "Too many attempts. Try again in 6 min.")
        XCTAssertEqual(text(.unreadable), text(.later(nil)))
    }

    func testNextAttemptClearsThePreviousError() async {
        let (model, fake) = makeModel()
        fake.error = NSError(domain: "test", code: 1)
        await model.signIn(email: "ana@example.com", password: "wrong")
        XCTAssertNotNil(model.errorMessage)
        fake.error = nil
        await model.signIn(email: "ana@example.com", password: "right-one")
        XCTAssertNil(model.errorMessage)
    }

    func testAppleSignInPassesTokenAndRawNonce() async {
        let (model, fake) = makeModel()
        await model.signInWithApple(idToken: "token", nonce: "raw-nonce")
        XCTAssertEqual(fake.calls, ["apple token raw-nonce"])
    }

    func testAppleFailureIsReported() async {
        let (model, fake) = makeModel()
        fake.error = NSError(domain: "test", code: 1)
        await model.signInWithApple(idToken: "token", nonce: "n")
        XCTAssertEqual(model.errorMessage, String(localized: "Couldn't sign in with Apple. Try again."))
    }

    func testSigningOutIsAChoiceAndNeedsNoMessage() async {
        let (model, fake) = makeModel()
        fake.states = [ana]
        fake.staysOpen = true
        let listening = Task { await model.listen() }
        defer { listening.cancel() }
        await until { model.user != nil }
        model.signOut()
        await until { model.state == .signedOut }
        XCTAssertEqual(fake.calls, ["signOut"])
        XCTAssertTrue(model.choseSignOut)
        XCTAssertNil(model.infoMessage)
    }

    func testASessionThatEndsByItselfIsExplained() async {
        let (model, fake) = makeModel()
        fake.states = [ana, nil]
        await model.listen()
        XCTAssertFalse(model.choseSignOut)
        XCTAssertNotNil(model.infoMessage)
    }

    func testAStartWithoutASessionSaysNothing() async {
        let (model, fake) = makeModel()
        fake.states = [nil]
        await model.listen()
        XCTAssertNil(model.infoMessage)
        XCTAssertFalse(model.choseSignOut, "Unsent ticks must not be erased then")
    }

    func testSigningInAgainForgetsTheChoice() async {
        let (model, fake) = makeModel()
        model.signOut()
        fake.states = [nil, ana]
        await model.listen()
        XCTAssertFalse(model.choseSignOut)
    }
}

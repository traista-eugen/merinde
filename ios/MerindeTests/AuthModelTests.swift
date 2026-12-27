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
        fake.error = AuthServiceError.unavailable
        await model.signUp(email: "ana@example.com", password: "secret123")
        XCTAssertEqual(model.errorMessage, String(localized: "Merinde isn't available right now. Try again in a moment."))
    }

    func testWhatTheBackendsRefusalsMean() {
        XCTAssertEqual(AuthServiceError(status: 500, code: "unexpected_failure"), .unavailable)
        XCTAssertEqual(AuthServiceError(status: 429, code: "over_email_send_rate_limit"), .unavailable)
        XCTAssertEqual(AuthServiceError(status: 400, code: "email_not_confirmed"), .emailNotConfirmed)
        XCTAssertNil(AuthServiceError(status: 400, code: "invalid_credentials"))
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

    func testSignUpNeedingConfirmationExplainsWhat() async {
        let (model, fake) = makeModel()
        fake.signUpOutcome = .confirmationRequired
        await model.signUp(email: "ana@example.com", password: "secret123")
        XCTAssertEqual(fake.calls, ["signUp ana@example.com secret123"])
        XCTAssertNotNil(model.infoMessage)
        XCTAssertNil(model.errorMessage)
    }

    func testSignUpWithSessionHasNoMessage() async {
        let (model, fake) = makeModel()
        fake.signUpOutcome = .signedIn
        await model.signUp(email: "ana@example.com", password: "secret123")
        XCTAssertNil(model.infoMessage)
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

    func testSignOutFailureIsReported() async {
        let (model, fake) = makeModel()
        fake.error = NSError(domain: "test", code: 1)
        await model.signOut()
        XCTAssertEqual(model.errorMessage, String(localized: "Couldn't sign out. Try again."))
    }

    func testSignOutFailureAfterTheSessionIsGoneShowsNoError() async {
        let (model, fake) = makeModel()
        fake.states = [nil]
        await model.listen()
        fake.error = URLError(.notConnectedToInternet)
        await model.signOut()
        XCTAssertEqual(fake.calls, ["signOut"])
        XCTAssertNil(model.errorMessage)
    }

    func testSignOutCallsTheService() async {
        let (model, fake) = makeModel()
        await model.signOut()
        XCTAssertEqual(fake.calls, ["signOut"])
        XCTAssertNil(model.errorMessage)
    }
}

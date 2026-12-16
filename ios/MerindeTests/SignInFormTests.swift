import XCTest
@testable import Merinde

final class SignInFormTests: XCTestCase {
    func testAcceptsOrdinaryEmails() {
        XCTAssertTrue(SignInForm.isValidEmail("ana@example.com"))
        XCTAssertTrue(SignInForm.isValidEmail("  ana.pop+food@mail.example.ro  "))
    }

    func testRejectsMalformedEmails() {
        for bad in ["", "   ", "ana", "ana@", "@example.com", "ana@example", "ana@.com", "ana@example.",
                    "a na@example.com", "ana@@example.com", "ana@example.com@x.com"] {
            XCTAssertFalse(SignInForm.isValidEmail(bad), bad)
        }
    }

    func testSignInOnlyNeedsSomePassword() {
        XCTAssertTrue(SignInForm.canSubmit(mode: .signIn, email: "ana@example.com", password: "abc"))
        XCTAssertFalse(SignInForm.canSubmit(mode: .signIn, email: "ana@example.com", password: ""))
        XCTAssertFalse(SignInForm.canSubmit(mode: .signIn, email: "nope", password: "abcdefgh"))
    }

    func testSignUpNeedsEightCharacters() {
        XCTAssertFalse(SignInForm.canSubmit(mode: .signUp, email: "ana@example.com", password: "1234567"))
        XCTAssertTrue(SignInForm.canSubmit(mode: .signUp, email: "ana@example.com", password: "12345678"))
    }
}

import XCTest
@testable import Merinde

final class InviteCodeTests: XCTestCase {
    func testAcceptsAWellFormedCode() {
        XCTAssertEqual(InviteCode("ABCDEFGH")?.rawValue, "ABCDEFGH")
        XCTAssertEqual(InviteCode("K7M2-QX9P")?.rawValue, "K7M2QX9P")
    }

    func testIgnoresCaseSpacesAndDashes() {
        XCTAssertEqual(InviteCode("  k7m2 - qx9p \n")?.rawValue, "K7M2QX9P")
    }

    func testRefusesLookAlikeCharacters() {
        for bad in ["ABCDEFG0", "ABCDEFGO", "ABCDEFG1", "ABCDEFGI"] {
            XCTAssertNil(InviteCode(bad), bad)
        }
    }

    func testRefusesWrongLengths() {
        XCTAssertNil(InviteCode(""))
        XCTAssertNil(InviteCode("ABCDEFG"))
        XCTAssertNil(InviteCode("ABCDEFGHJ"))
    }

    func testRefusesOtherCharacters() {
        XCTAssertNil(InviteCode("ABCDÉFGH"))
        XCTAssertNil(InviteCode("ABCD_FGH"))
    }

    func testFormatsWithADash() {
        XCTAssertEqual(InviteCode("K7M2QX9P")?.formatted, "K7M2-QX9P")
    }

    func testLinkRoundTrips() throws {
        let code = try XCTUnwrap(InviteCode("K7M2QX9P"))
        let url = InviteLink.url(for: code)
        XCTAssertEqual(url.absoluteString, "merinde://join?code=K7M2QX9P")
        XCTAssertEqual(InviteLink.code(from: url), code)
    }

    func testLinkSchemeAndHostIgnoreCase() throws {
        let url = try XCTUnwrap(URL(string: "MERINDE://Join?code=k7m2qx9p"))
        XCTAssertEqual(InviteLink.code(from: url)?.rawValue, "K7M2QX9P")
    }

    func testOtherLinksAreNotInvites() throws {
        for text in [
            "https://example.com/join?code=K7M2QX9P",
            "merinde://settings?code=K7M2QX9P",
            "merinde://join",
            "merinde://join?code=short",
            "merinde://join?other=K7M2QX9P",
        ] {
            XCTAssertNil(InviteLink.code(from: try XCTUnwrap(URL(string: text))), text)
        }
    }

    func testAPastedLinkWorksAsACode() {
        XCTAssertEqual(InviteCode(" merinde://join?code=K7M2QX9P ")?.rawValue, "K7M2QX9P")
        XCTAssertNil(InviteCode("https://example.com/K7M2QX9P"))
    }

    func testInviteUsability() throws {
        let code = try XCTUnwrap(InviteCode("K7M2QX9P"))
        let now = Date()
        XCTAssertTrue(InviteInfo(code: code, expiresAt: now + 60, uses: 4, maxUses: 5).isUsable(at: now))
        XCTAssertFalse(InviteInfo(code: code, expiresAt: now + 60, uses: 5, maxUses: 5).isUsable(at: now))
        XCTAssertFalse(InviteInfo(code: code, expiresAt: now - 1, uses: 0, maxUses: 5).isUsable(at: now))
    }

    func testMemberInitials() {
        let id = UUID()
        XCTAssertEqual(HouseholdMember(userID: id, displayName: "Ana Popescu", role: .owner).initials, "AP")
        XCTAssertEqual(HouseholdMember(userID: id, displayName: "  bogdan ", role: .member).initials, "B")
        XCTAssertEqual(HouseholdMember(userID: id, displayName: "Ana Maria Popescu", role: .member).initials, "AM")
        XCTAssertEqual(HouseholdMember(userID: id, displayName: nil, role: .member).initials, "?")
        XCTAssertEqual(HouseholdMember(userID: id, displayName: "", role: .member).initials, "?")
    }

    func testSqlStatesMapToErrors() {
        XCTAssertEqual(HouseholdError(sqlState: "23505"), .alreadyInHousehold)
        XCTAssertEqual(HouseholdError(sqlState: "P0002"), .invalidInvite)
        XCTAssertEqual(HouseholdError(sqlState: "42501"), .notAllowed)
        XCTAssertNil(HouseholdError(sqlState: "23514"))
        XCTAssertNil(HouseholdError(sqlState: nil))
    }
}

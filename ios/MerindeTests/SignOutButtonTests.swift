import XCTest
@testable import Merinde

@MainActor
final class SignOutButtonTests: XCTestCase {
    func testSaysWhatWouldBeLost() throws {
        XCTAssertNil(SignOutButton.warning(photos: 0, receipts: 0), "Nothing to ask about")
        let photos = try XCTUnwrap(SignOutButton.warning(photos: 1, receipts: 0)), receipts = try XCTUnwrap(SignOutButton.warning(photos: 0, receipts: 2))
        XCTAssertTrue(photos.hasPrefix("1 photo "), photos)
        XCTAssertTrue(receipts.hasPrefix("2 receipts "), receipts)
        let both = try XCTUnwrap(SignOutButton.warning(photos: 1, receipts: 2))
        XCTAssertTrue(both.hasPrefix("1 photo and 2 receipts "), both)
    }
}

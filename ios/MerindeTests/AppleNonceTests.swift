import XCTest
@testable import Merinde

final class AppleNonceTests: XCTestCase {
    func testSHA256MatchesKnownVectors() {
        XCTAssertEqual(AppleNonce.sha256("abc"),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(AppleNonce.sha256(""),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testRandomHasTheRequestedLengthAndAlphabet() {
        let nonce = AppleNonce.random(length: 40)
        XCTAssertEqual(nonce.count, 40)
        XCTAssertTrue(nonce.allSatisfy { AppleNonce.alphabet.contains($0) })
    }

    func testAlphabetHas64UniqueCharacters() {
        XCTAssertEqual(AppleNonce.alphabet.count, 64)
        XCTAssertEqual(Set(AppleNonce.alphabet).count, 64)
    }

    func testRandomValuesDiffer() {
        XCTAssertNotEqual(AppleNonce.random(), AppleNonce.random())
    }
}

import XCTest
@testable import Merinde

final class AppConfigTests: XCTestCase {
    private func server(_ text: String) -> String? { AppConfig(info: ["MerindeServer": text])?.server.absoluteString }

    func testReadsAndTrimsTheAddress() {
        XCTAssertEqual(server(" https://merinde.example \n"), "https://merinde.example")
    }

    func testPlainHTTPOnlyToThisMac() {
        XCTAssertNotNil(server("http://localhost:8080"))
        XCTAssertNotNil(server("http://127.0.0.1:8080"))
        XCTAssertNotNil(server("http://[::1]:8080"))
        XCTAssertNil(server("http://merinde.example"), "The token would be readable on the way")
        XCTAssertNil(server("http://localhost.example"))
        XCTAssertNil(server("http://192.168.1.5:8080"))
    }

    func testNoPath() {
        XCTAssertNotNil(server("https://merinde.example/"))
        for path in ["/api", "/v1", "/v1/", "//", "/%20"] { XCTAssertNil(server("https://merinde.example" + path), path) }
    }

    func testMissingOrOddAddressesGiveNil() {
        XCTAssertNil(AppConfig(info: nil))
        XCTAssertNil(AppConfig(info: [:]))
        for odd in ["", "merinde.example", "ftp://merinde.example", "https://", "https:", "https://ana:secret@merinde.example", "https://merinde.example?a=b"] {
            XCTAssertNil(server(odd), odd)
        }
    }
}

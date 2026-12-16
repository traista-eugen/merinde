import XCTest
@testable import Merinde

final class AppConfigTests: XCTestCase {
    func testReadsURLAndKey() {
        let config = AppConfig(info: ["SupabaseURL": "https://abc.supabase.co", "SupabaseKey": "key"])
        XCTAssertEqual(config?.supabaseURL, URL(string: "https://abc.supabase.co"))
        XCTAssertEqual(config?.supabaseKey, "key")
    }

    func testTrimsWhitespace() {
        let config = AppConfig(info: ["SupabaseURL": " https://abc.supabase.co \n", "SupabaseKey": " key "])
        XCTAssertEqual(config?.supabaseKey, "key")
        XCTAssertNotNil(config)
    }

    func testLocalSupabaseOverHTTPIsAllowed() {
        XCTAssertNotNil(AppConfig(info: ["SupabaseURL": "http://127.0.0.1:54321", "SupabaseKey": "key"]))
    }

    func testMissingOrEmptyValuesGiveNil() {
        XCTAssertNil(AppConfig(info: nil))
        XCTAssertNil(AppConfig(info: [:]))
        XCTAssertNil(AppConfig(info: ["SupabaseURL": "", "SupabaseKey": ""]))
        XCTAssertNil(AppConfig(info: ["SupabaseURL": "https://abc.supabase.co", "SupabaseKey": ""]))
        XCTAssertNil(AppConfig(info: ["SupabaseURL": "", "SupabaseKey": "key"]))
    }

    func testUneditedExamplePlaceholdersCountAsMissing() {
        XCTAssertNil(AppConfig(info: ["SupabaseURL": "https://YOUR-PROJECT-REF.supabase.co", "SupabaseKey": "YOUR-PUBLISHABLE-KEY"]))
        XCTAssertNil(AppConfig(info: ["SupabaseURL": "https://abc.supabase.co", "SupabaseKey": "YOUR-PUBLISHABLE-KEY"]))
        XCTAssertNil(AppConfig(info: ["SupabaseURL": "https://YOUR-PROJECT-REF.supabase.co", "SupabaseKey": "key"]))
    }

    func testCustomDomainContainingYourIsNotAPlaceholder() {
        XCTAssertNotNil(AppConfig(info: ["SupabaseURL": "https://api.your-kitchen.example", "SupabaseKey": "key"]))
    }

    func testRejectsNonWebURLs() {
        XCTAssertNil(AppConfig(info: ["SupabaseURL": "abc.supabase.co", "SupabaseKey": "key"]))
        XCTAssertNil(AppConfig(info: ["SupabaseURL": "ftp://abc.supabase.co", "SupabaseKey": "key"]))
        XCTAssertNil(AppConfig(info: ["SupabaseURL": "https://", "SupabaseKey": "key"]))
    }
}

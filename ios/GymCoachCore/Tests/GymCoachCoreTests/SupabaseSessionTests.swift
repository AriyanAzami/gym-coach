import XCTest
@testable import GymCoachCore

final class SupabaseSessionTests: XCTestCase {
    private let stored = #"""
    {"access_token":"aaa.bbb.ccc","token_type":"bearer","expires_in":3600,"expires_at":1772450000,"refresh_token":"refresh-fake","user":{"id":"00000000-0000-4000-8000-000000000001","aud":"authenticated"}}
    """#

    func testProjectRefAndStorageKeyComeFromTheHost() {
        let config = SupabaseConfig(url: URL(string: "https://abcdefghijklmnop.supabase.co")!, anonKey: "anon-test-key")
        XCTAssertEqual(config.projectRef, "abcdefghijklmnop")
        XCTAssertEqual(config.authStorageKey, "sb-abcdefghijklmnop-auth-token")
        XCTAssertEqual(config.readSessionJavaScript, #"window.localStorage.getItem("sb-abcdefghijklmnop-auth-token")"#)
    }

    func testPublicConfigMatchesTheWebApp() throws {
        XCTAssertEqual(SupabaseConfig.public.url.absoluteString, "https://pdioiedbpiryccrtrynn.supabase.co")
        XCTAssertEqual(SupabaseConfig.public.projectRef, "pdioiedbpiryccrtrynn")
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let webConfig = try String(contentsOf: repo.appendingPathComponent("app/js/config.js"), encoding: .utf8)
        XCTAssertTrue(webConfig.contains("SUPABASE_ANON_KEY = '\(SupabaseConfig.public.anonKey)'"))
        XCTAssertTrue(webConfig.contains("SUPABASE_URL = '\(SupabaseConfig.public.url.absoluteString)'"))
    }

    func testParsesTheStoredSession() throws {
        let token = try SessionToken(json: stored)
        XCTAssertEqual(token.accessToken, "aaa.bbb.ccc")
        XCTAssertEqual(token.refreshToken, "refresh-fake")
        XCTAssertEqual(token.userID, "00000000-0000-4000-8000-000000000001")
        XCTAssertEqual(token.expiresAt, Date(timeIntervalSince1970: 1_772_450_000))
    }

    func testExpiry() throws {
        let token = try SessionToken(json: stored)
        XCTAssertFalse(token.isExpired(now: Date(timeIntervalSince1970: 1_772_449_999)))
        XCTAssertTrue(token.isExpired(now: Date(timeIntervalSince1970: 1_772_450_000)))
        XCTAssertTrue(token.isExpired(now: Date(timeIntervalSince1970: 1_772_460_000)))
    }

    func testMalformedSessions() {
        for json in ["", "null", "{}", #"{"access_token":"x","expires_at":1}"#, #"{"access_token":"","expires_at":1,"user":{"id":"u"}}"#] {
            XCTAssertThrowsError(try SessionToken(json: json)) { error in
                XCTAssertEqual(error as? SessionTokenError, .malformed)
            }
        }
    }
}

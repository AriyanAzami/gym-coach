import GymCoachCore
import XCTest
@testable import GymCoach

@MainActor
private final class FakeSessionHost: WebSessionHost {
    /// The last response repeats once the others are used up.
    private var responses: [String?]
    private(set) var expressions: [String] = []
    private(set) var reloads = 0

    init(_ responses: [String?]) {
        self.responses = responses
    }

    func evaluateString(_ expression: String) async throws -> String? {
        expressions.append(expression)
        return responses.count > 1 ? responses.removeFirst() : responses.first ?? nil
    }

    func reloadAndWait() async {
        reloads += 1
    }
}

private let now = TestData.at("2026-03-02T12:00:00Z")

private func sessionJSON(accessToken: String = "test-access-token", expiresAt: Date) -> String {
    #"{"access_token":"\#(accessToken)","refresh_token":"test-refresh-token","token_type":"bearer","expires_at":\#(Int(expiresAt.timeIntervalSince1970)),"user":{"id":"00000000-0000-0000-0000-000000000001"}}"#
}

final class SessionBridgeTests: XCTestCase {
    @MainActor
    private func bridge(_ host: FakeSessionHost) -> SessionBridge {
        SessionBridge(host: host, config: TestData.config, now: { now }, refreshPolls: 3, pollInterval: .zero)
    }

    @MainActor
    private func assertSignedOut(_ bridge: SessionBridge, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await bridge.currentToken()
            XCTFail("expected signedOut", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? SessionBridgeError, .signedOut, file: file, line: line)
            XCTAssertEqual(error.localizedDescription, "Sign in on the web app first.", file: file, line: line)
        }
    }

    @MainActor
    func testMissingSessionAsksToSignInWithoutReloading() async {
        let host = FakeSessionHost([nil])
        await assertSignedOut(bridge(host))
        XCTAssertEqual(host.expressions, [#"window.localStorage.getItem("sb-example-ref-auth-token")"#])
        XCTAssertEqual(host.reloads, 0)
    }

    @MainActor
    func testMalformedSessionAsksToSignIn() async {
        let host = FakeSessionHost([#"{"access_token":""}"#])
        await assertSignedOut(bridge(host))
        XCTAssertEqual(host.reloads, 0)
    }

    @MainActor
    func testValidSessionIsReturnedAsIs() async throws {
        let host = FakeSessionHost([sessionJSON(expiresAt: now.addingTimeInterval(3600))])
        let token = try await bridge(host).currentToken()
        XCTAssertEqual(token.accessToken, "test-access-token")
        XCTAssertEqual(token.userID, "00000000-0000-0000-0000-000000000001")
        XCTAssertEqual(host.reloads, 0)
    }

    @MainActor
    func testExpiredSessionReloadsOnceAndUsesTheRefreshedToken() async throws {
        let host = FakeSessionHost([
            sessionJSON(accessToken: "old-token", expiresAt: now.addingTimeInterval(-60)),
            sessionJSON(accessToken: "old-token", expiresAt: now.addingTimeInterval(-60)),
            sessionJSON(accessToken: "fresh-token", expiresAt: now.addingTimeInterval(3600)),
        ])
        let token = try await bridge(host).currentToken()
        XCTAssertEqual(token.accessToken, "fresh-token")
        XCTAssertEqual(host.reloads, 1)
        XCTAssertEqual(host.expressions.count, 3)
    }

    @MainActor
    func testSessionAboutToExpireCountsAsExpired() async throws {
        let host = FakeSessionHost([
            sessionJSON(accessToken: "old-token", expiresAt: now.addingTimeInterval(5)),
            sessionJSON(accessToken: "fresh-token", expiresAt: now.addingTimeInterval(3600)),
        ])
        let token = try await bridge(host).currentToken()
        XCTAssertEqual(token.accessToken, "fresh-token")
        XCTAssertEqual(host.reloads, 1)
    }

    @MainActor
    func testSessionStillExpiredAfterReloadAsksToSignIn() async {
        let host = FakeSessionHost([sessionJSON(expiresAt: now.addingTimeInterval(-60))])
        await assertSignedOut(bridge(host))
        XCTAssertEqual(host.reloads, 1)
        XCTAssertEqual(host.expressions.count, 4)
    }
}

final class LinkPolicyTests: XCTestCase {
    private let app = URL(string: "https://owner.example.io/gym-coach/")!

    private func decide(_ url: String, mainFrame: Bool?) -> LinkPolicy {
        LinkPolicy.decide(url: URL(string: url)!, appURL: app, targetIsMainFrame: mainFrame)
    }

    func testSameHostStaysInTheWebView() {
        XCTAssertEqual(decide("https://owner.example.io/gym-coach/?tab=coach", mainFrame: true), .allow)
        XCTAssertEqual(decide("https://OWNER.example.io/gym-coach/", mainFrame: nil), .loadInPlace)
    }

    func testOtherHostsOpenInSafari() {
        XCTAssertEqual(decide("https://docs.example.org/page", mainFrame: true), .openExternally)
        XCTAssertEqual(decide("https://docs.example.org/page", mainFrame: nil), .openExternally)
        XCTAssertEqual(decide("tel:+15550100", mainFrame: true), .openExternally)
    }

    func testEmbeddedFramesAndInlineSchemesLoad() {
        XCTAssertEqual(decide("https://video.example.org/embed/1", mainFrame: false), .allow)
        XCTAssertEqual(decide("about:blank", mainFrame: true), .allow)
    }
}

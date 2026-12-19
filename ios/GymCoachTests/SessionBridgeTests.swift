import GymCoachCore
import XCTest
@testable import GymCoach

@MainActor
private final class FakeSessionHost: WebSessionHost {
    /// The last response repeats once the others are used up.
    private var responses: [String?]
    private(set) var expressions: [String] = []

    init(_ responses: [String?]) {
        self.responses = responses
    }

    func evaluateString(_ expression: String) async throws -> String? {
        expressions.append(expression)
        return responses.count > 1 ? responses.removeFirst() : responses.first ?? nil
    }
}

private let now = TestData.at("2026-03-02T12:00:00Z")

private func sessionJSON(accessToken: String = "test-access-token", expiresAt: Date) -> String {
    #"{"access_token":"\#(accessToken)","refresh_token":"test-refresh-token","token_type":"bearer","expires_at":\#(Int(expiresAt.timeIntervalSince1970)),"user":{"id":"00000000-0000-0000-0000-000000000001"}}"#
}

final class SessionBridgeTests: XCTestCase {
    @MainActor
    private func bridge(_ host: FakeSessionHost, sleeps: Box<[Duration]> = Box([])) -> SessionBridge {
        SessionBridge(
            host: host,
            config: TestData.config,
            now: { now },
            refreshTimeout: .seconds(20),
            pollInterval: .milliseconds(500),
            sleep: { sleeps.value.append($0) }
        )
    }

    @MainActor
    private func assertError(_ expected: SessionBridgeError, _ bridge: SessionBridge, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await bridge.currentToken()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? SessionBridgeError, expected, file: file, line: line)
        }
    }

    @MainActor
    func testMissingSessionAsksToSignInWithoutWaiting() async {
        let host = FakeSessionHost([nil])
        let sleeps = Box<[Duration]>([])
        await assertError(.signedOut, bridge(host, sleeps: sleeps))
        XCTAssertEqual(host.expressions, [#"window.localStorage.getItem("sb-example-ref-auth-token")"#])
        XCTAssertEqual(sleeps.value, [])
        XCTAssertEqual(SessionBridgeError.signedOut.localizedDescription, "Sign in on the web app first.")
    }

    @MainActor
    func testMalformedSessionAsksToSignIn() async {
        let host = FakeSessionHost([#"{"access_token":""}"#])
        await assertError(.signedOut, bridge(host))
    }

    @MainActor
    func testValidSessionIsReturnedAsIs() async throws {
        let host = FakeSessionHost([sessionJSON(expiresAt: now.addingTimeInterval(3600))])
        let sleeps = Box<[Duration]>([])
        let token = try await bridge(host, sleeps: sleeps).currentToken()
        XCTAssertEqual(token.accessToken, "test-access-token")
        XCTAssertEqual(token.userID, "00000000-0000-0000-0000-000000000001")
        XCTAssertEqual(sleeps.value, [])
    }

    @MainActor
    func testExpiredSessionIsPolledUntilTheWebAppRefreshesIt() async throws {
        let host = FakeSessionHost([
            sessionJSON(accessToken: "old-token", expiresAt: now.addingTimeInterval(-60)),
            sessionJSON(accessToken: "old-token", expiresAt: now.addingTimeInterval(-60)),
            sessionJSON(accessToken: "fresh-token", expiresAt: now.addingTimeInterval(3600)),
        ])
        let sleeps = Box<[Duration]>([])
        let token = try await bridge(host, sleeps: sleeps).currentToken()
        XCTAssertEqual(token.accessToken, "fresh-token")
        XCTAssertEqual(sleeps.value, [.milliseconds(500), .milliseconds(500)])
        XCTAssertEqual(host.expressions.count, 3)
    }

    @MainActor
    func testSessionAboutToExpireCountsAsExpired() async throws {
        let host = FakeSessionHost([
            sessionJSON(accessToken: "old-token", expiresAt: now.addingTimeInterval(5)),
            sessionJSON(accessToken: "fresh-token", expiresAt: now.addingTimeInterval(3600)),
        ])
        let sleeps = Box<[Duration]>([])
        let token = try await bridge(host, sleeps: sleeps).currentToken()
        XCTAssertEqual(token.accessToken, "fresh-token")
        XCTAssertEqual(sleeps.value.count, 1)
    }

    @MainActor
    func testSessionStillExpiredAfterTwentySecondsAsksToOpenTheWebApp() async {
        let host = FakeSessionHost([sessionJSON(expiresAt: now.addingTimeInterval(-60))])
        let sleeps = Box<[Duration]>([])
        await assertError(.sessionExpired, bridge(host, sleeps: sleeps))
        XCTAssertEqual(sleeps.value.count, 40)
        XCTAssertEqual(sleeps.value.reduce(Duration.zero, +), .seconds(20))
        XCTAssertEqual(host.expressions.count, 41)
        XCTAssertTrue(SessionBridgeError.sessionExpired.localizedDescription.contains("Open the web app and wait a moment"))
        XCTAssertTrue(ErrorText.offersWebReload(SessionBridgeError.sessionExpired))
        XCTAssertFalse(ErrorText.offersWebReload(SessionBridgeError.signedOut))
    }

    @MainActor
    func testSessionSignedOutWhileWaitingAsksToSignIn() async {
        let host = FakeSessionHost([sessionJSON(expiresAt: now.addingTimeInterval(-60)), nil])
        let sleeps = Box<[Duration]>([])
        await assertError(.signedOut, bridge(host, sleeps: sleeps))
        XCTAssertEqual(sleeps.value.count, 1)
    }

    @MainActor
    func testExpiredSessionRefreshesNativelyAndWritesBackToWebStorage() async throws {
        let host = FakeSessionHost([sessionJSON(accessToken: "expired-token", expiresAt: now.addingTimeInterval(-60))])
        let refreshedBody = sessionJSON(accessToken: "native-fresh-token", expiresAt: now.addingTimeInterval(3600))
        let transport = RecordingTransport([TestData.json(refreshedBody)])
        let bridge = SessionBridge(
            host: host,
            config: TestData.config,
            now: { now },
            refreshTimeout: .seconds(20),
            pollInterval: .milliseconds(500),
            sleep: { _ in XCTFail("should not poll when native refresh transport is provided") },
            refreshTransport: transport
        )

        let token = try await bridge.currentToken()
        XCTAssertEqual(token.accessToken, "native-fresh-token")
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.url.path(), "/auth/v1/token")
        XCTAssertEqual(host.expressions.count, 2)
        XCTAssertTrue(host.expressions[1].contains("window.localStorage.setItem"))
    }

    func testHideNavScriptHidesWebTabBarAndCollapsesBarBottom() {
        XCTAssertTrue(WebController.hideNavCSS.contains("#tabbar"))
        XCTAssertTrue(WebController.hideNavCSS.contains("display: none !important"))
        XCTAssertTrue(WebController.hideNavCSS.contains("--bar-bottom"))
        XCTAssertTrue(WebController.hideNavScript.contains("native-hide-nav"))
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

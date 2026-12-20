import Foundation
import GymCoachCore
@testable import GymCoach

actor RecordingTransport: HTTPTransport {
    private(set) var requests: [HTTPRequest] = []
    private var responses: [HTTPResponse]

    init(_ responses: [HTTPResponse] = []) {
        self.responses = responses
    }

    func enqueue(_ response: HTTPResponse) {
        responses.append(response)
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        return responses.isEmpty ? HTTPResponse(status: 200, body: Data("[]".utf8)) : responses.removeFirst()
    }
}

actor Recorder<Value: Sendable> {
    private(set) var values: [Value] = []

    func record(_ value: Value) {
        values.append(value)
    }
}

@MainActor
final class Box<Value> {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

enum TestData {
    static let utc = TimeZone(identifier: "UTC")!
    static let config = SupabaseConfig(url: URL(string: "https://example-ref.supabase.co")!, anonKey: "anon-test-key")

    static func json(_ text: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, body: Data(text.utf8))
    }

    static func day(_ text: String) -> LocalDate {
        LocalDate(text)!
    }

    static func at(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)!
    }

    static func token(expiresAt: Date = Date(timeIntervalSinceNow: 3600)) -> SessionToken {
        SessionToken(accessToken: "test-access-token", refreshToken: "test-refresh-token", expiresAt: expiresAt, userID: "00000000-0000-0000-0000-000000000001")
    }

    static func query(_ request: HTTPRequest) -> [String] {
        (URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { "\($0.name)=\($0.value ?? "")" }
    }

    static func bodyRows(_ request: HTTPRequest) throws -> [[String: Any]] {
        guard let body = request.body else { return [] }
        return try JSONSerialization.jsonObject(with: body) as? [[String: Any]] ?? []
    }
}

import Foundation
import GymCoachCore

enum SessionBridgeError: LocalizedError, Hashable, Sendable {
    case signedOut
    case sessionExpired

    var errorDescription: String? {
        switch self {
        case .signedOut: "Sign in on the web app first."
        case .sessionExpired: "Your sign-in has expired. Open the web app and wait a moment for it to refresh, then try again."
        }
    }
}

@MainActor
protocol WebSessionHost: AnyObject {
    /// The result of a JavaScript expression when it is a string, nil otherwise.
    func evaluateString(_ expression: String) async throws -> String?
}

/// Borrows the session supabase-js keeps in the web view's localStorage rather
/// than signing in natively. The web app already owns sign-in and token
/// refresh, so the phone never asks for or stores a password, and there is one
/// session to keep alive instead of two that can drift apart.
@MainActor
final class SessionBridge {
    /// A token this close to expiry could lapse between the read and the request.
    private static let expiryMargin: TimeInterval = 30

    private let host: any WebSessionHost
    private let config: SupabaseConfig
    private let now: @Sendable () -> Date
    private let refreshTimeout: Duration
    private let pollInterval: Duration
    private let sleep: @MainActor (Duration) async throws -> Void

    init(
        host: any WebSessionHost,
        config: SupabaseConfig = AppConfig.supabase,
        now: @escaping @Sendable () -> Date = { Date() },
        refreshTimeout: Duration = .seconds(20),
        pollInterval: Duration = .milliseconds(500),
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.host = host
        self.config = config
        self.now = now
        self.refreshTimeout = refreshTimeout
        self.pollInterval = pollInterval
        self.sleep = sleep
    }

    /// supabase-js refreshes an expiring session by itself while the page is
    /// open, so an expired one is waited on, never forced by reloading the
    /// page: a reload would drop whatever the owner has typed into it.
    func currentToken() async throws -> SessionToken {
        guard let stored = try await storedToken() else { throw SessionBridgeError.signedOut }
        if isUsable(stored) { return stored }

        var waited: Duration = .zero
        while waited < refreshTimeout {
            try await sleep(pollInterval)
            waited += pollInterval
            guard let token = try await storedToken() else { throw SessionBridgeError.signedOut }
            if isUsable(token) { return token }
        }
        throw SessionBridgeError.sessionExpired
    }

    private func storedToken() async throws -> SessionToken? {
        guard let json = try await host.evaluateString(config.readSessionJavaScript) else { return nil }
        return try? SessionToken(json: json)
    }

    private func isUsable(_ token: SessionToken) -> Bool {
        !token.isExpired(now: now().addingTimeInterval(Self.expiryMargin))
    }
}

import Foundation
import GymCoachCore

enum SessionBridgeError: LocalizedError, Hashable, Sendable {
    case signedOut

    var errorDescription: String? {
        switch self {
        case .signedOut: "Sign in on the web app first."
        }
    }
}

@MainActor
protocol WebSessionHost: AnyObject {
    /// The result of a JavaScript expression when it is a string, nil otherwise.
    func evaluateString(_ expression: String) async throws -> String?
    /// Reloads the page and returns once it has finished or failed loading.
    func reloadAndWait() async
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
    private let refreshPolls: Int
    private let pollInterval: Duration

    init(
        host: any WebSessionHost,
        config: SupabaseConfig = AppConfig.supabase,
        now: @escaping @Sendable () -> Date = { Date() },
        refreshPolls: Int = 10,
        pollInterval: Duration = .milliseconds(500)
    ) {
        self.host = host
        self.config = config
        self.now = now
        self.refreshPolls = max(1, refreshPolls)
        self.pollInterval = pollInterval
    }

    /// An expired session gets one page reload, which makes supabase-js refresh
    /// it; the refresh is a network call that can finish after the load does,
    /// so storage is polled for a while afterwards.
    func currentToken() async throws -> SessionToken {
        guard let stored = try await storedToken() else { throw SessionBridgeError.signedOut }
        if isUsable(stored) { return stored }

        await host.reloadAndWait()
        for attempt in 0..<refreshPolls {
            if attempt > 0 { try await Task.sleep(for: pollInterval) }
            if let token = try await storedToken(), isUsable(token) { return token }
        }
        throw SessionBridgeError.signedOut
    }

    private func storedToken() async throws -> SessionToken? {
        guard let json = try await host.evaluateString(config.readSessionJavaScript) else { return nil }
        return try? SessionToken(json: json)
    }

    private func isUsable(_ token: SessionToken) -> Bool {
        !token.isExpired(now: now().addingTimeInterval(Self.expiryMargin))
    }
}

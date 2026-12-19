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
    private let refreshTransport: (any HTTPTransport)?
    private var refreshTask: Task<SessionToken, any Error>?

    init(
        host: any WebSessionHost,
        config: SupabaseConfig = AppConfig.supabase,
        now: @escaping @Sendable () -> Date = { Date() },
        refreshTimeout: Duration = .seconds(20),
        pollInterval: Duration = .milliseconds(500),
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        refreshTransport: (any HTTPTransport)? = nil
    ) {
        self.host = host
        self.config = config
        self.now = now
        self.refreshTimeout = refreshTimeout
        self.pollInterval = pollInterval
        self.sleep = sleep
        self.refreshTransport = refreshTransport
    }

    /// Reads the current session from the web view's localStorage. When the
    /// access token is expired or about to lapse and a refresh transport is
    /// configured, refreshes natively (single-flight) and writes the updated
    /// session back to localStorage so a long workout never stalls on an
    /// off-screen web view.
    func currentToken() async throws -> SessionToken {
        guard let stored = try await storedToken() else { throw SessionBridgeError.signedOut }
        if isUsable(stored) { return stored }

        if let refreshTransport, let refreshToken = stored.refreshToken, !refreshToken.isEmpty {
            return try await refreshNatively(refreshToken: refreshToken, transport: refreshTransport)
        }

        var waited: Duration = .zero
        while waited < refreshTimeout {
            try await sleep(pollInterval)
            waited += pollInterval
            guard let token = try await storedToken() else { throw SessionBridgeError.signedOut }
            if isUsable(token) { return token }
        }
        throw SessionBridgeError.sessionExpired
    }

    private func refreshNatively(refreshToken: String, transport: any HTTPTransport) async throws -> SessionToken {
        if let existing = refreshTask {
            return try await existing.value
        }
        let config = self.config
        let now = self.now
        let task = Task<SessionToken, any Error> {
            do {
                let refreshed = try await SupabaseAuth.refreshSession(
                    config: config,
                    refreshToken: refreshToken,
                    transport: transport,
                    now: now()
                )
                _ = try? await host.evaluateString(config.writeSessionJavaScript(refreshed.rawJSON))
                return refreshed.token
            } catch SupabaseError.unauthorized(_) {
                throw SessionBridgeError.sessionExpired
            }
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func storedToken() async throws -> SessionToken? {
        guard let json = try await host.evaluateString(config.readSessionJavaScript) else { return nil }
        return try? SessionToken(json: json)
    }

    private func isUsable(_ token: SessionToken) -> Bool {
        !token.isExpired(now: now().addingTimeInterval(Self.expiryMargin))
    }
}

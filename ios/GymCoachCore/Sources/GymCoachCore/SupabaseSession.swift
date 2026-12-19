import Foundation

/// The project URL and anon key. Both are public identifiers, like a Firebase
/// web config; row-level security enforces access. The service-role key never
/// belongs here.
public struct SupabaseConfig: Hashable, Sendable {
    public let url: URL
    public let anonKey: String

    public init(url: URL, anonKey: String) {
        self.url = url
        self.anonKey = anonKey
    }

    /// Copied from `app/js/config.js`.
    public static let `public` = SupabaseConfig(
        url: URL(string: "https://pdioiedbpiryccrtrynn.supabase.co")!,
        anonKey: "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InBkaW9pZWRicGlyeWNjcnRyeW5uIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTM5OTk1MDcsImV4cCI6MjEwOTU3NTUwN30.g2Y3zOBs3YInn4gvt75JAcHUGLdJmxGxGWJyz1ABw7k"
    )

    /// The first label of the host, as supabase-js derives it.
    public var projectRef: String {
        String((url.host() ?? "").split(separator: ".").first ?? "")
    }

    /// Where supabase-js v2 keeps the session in the web view's localStorage.
    public var authStorageKey: String {
        "sb-\(projectRef)-auth-token"
    }

    /// An expression for `WKWebView.evaluateJavaScript` that returns the stored
    /// session JSON as a string, or null when signed out.
    public var readSessionJavaScript: String {
        "window.localStorage.getItem(\"\(authStorageKey)\")"
    }
}

public enum SessionTokenError: Error, Hashable, Sendable {
    case malformed
}

/// The parts of a supabase-js session the native code needs.
public struct SessionToken: Hashable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date
    public let userID: String

    public init(accessToken: String, refreshToken: String?, expiresAt: Date, userID: String) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.userID = userID
    }

    public init(json: String) throws {
        try self.init(data: Data(json.utf8))
    }

    public init(data: Data) throws {
        struct Raw: Decodable {
            struct User: Decodable { let id: String }
            let access_token: String
            let refresh_token: String?
            let expires_at: Double
            let user: User
        }
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data), !raw.access_token.isEmpty else {
            throw SessionTokenError.malformed
        }
        self.init(
            accessToken: raw.access_token,
            refreshToken: raw.refresh_token,
            expiresAt: Date(timeIntervalSince1970: raw.expires_at),
            userID: raw.user.id
        )
    }

    public func isExpired(now: Date) -> Bool {
        now >= expiresAt
    }
}

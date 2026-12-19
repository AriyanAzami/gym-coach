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

    /// Writes a refreshed session JSON string back into supabase-js's
    /// localStorage key so the web view stays in sync with a native refresh.
    public func writeSessionJavaScript(_ sessionJSON: String) -> String {
        let encoded = (try? JSONEncoder().encode(sessionJSON))
            .map { String(decoding: $0, as: UTF8.self) } ?? "null"
        return "(window.localStorage.setItem(\"\(authStorageKey)\", \(encoded)), null)"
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

    public init(data: Data, now: Date = Date()) throws {
        struct Raw: Decodable {
            struct User: Decodable { let id: String }
            let access_token: String
            let refresh_token: String?
            let expires_at: Double?
            let expires_in: Double?
            let user: User
        }
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data), !raw.access_token.isEmpty else {
            throw SessionTokenError.malformed
        }
        let expiry: Double
        if let expiresAt = raw.expires_at {
            expiry = expiresAt
        } else if let expiresIn = raw.expires_in {
            expiry = now.timeIntervalSince1970 + expiresIn
        } else {
            throw SessionTokenError.malformed
        }
        self.init(
            accessToken: raw.access_token,
            refreshToken: raw.refresh_token,
            expiresAt: Date(timeIntervalSince1970: expiry),
            userID: raw.user.id
        )
    }

    public func isExpired(now: Date) -> Bool {
        now >= expiresAt
    }
}

public struct RefreshedSession: Hashable, Sendable {
    public let token: SessionToken
    public let rawJSON: String

    public init(token: SessionToken, rawJSON: String) {
        self.token = token
        self.rawJSON = rawJSON
    }
}

/// Refreshes an expired Supabase session natively using its refresh token, so a
/// long workout never stalls waiting on an off-screen web view.
public enum SupabaseAuth {
    public static func refreshSession(
        config: SupabaseConfig,
        refreshToken: String,
        transport: any HTTPTransport,
        now: Date = Date()
    ) async throws -> RefreshedSession {
        let endpoint = config.url.appending(path: "auth/v1/token")
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw SupabaseError.invalidURL
        }
        components.queryItems = [URLQueryItem(name: "grant_type", value: "refresh_token")]
        guard let url = components.url else { throw SupabaseError.invalidURL }

        let body = try JSONEncoder().encode(["refresh_token": refreshToken])
        let request = HTTPRequest(
            method: "POST",
            url: url,
            headers: [
                "apikey": config.anonKey,
                "Content-Type": "application/json",
                "Accept": "application/json",
            ],
            body: body
        )

        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as SupabaseError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SupabaseError.transport(error.localizedDescription)
        }

        guard (200..<300).contains(response.status) else {
            if response.status == 400 || response.status == 401 {
                struct AuthErrorBody: Decodable {
                    let msg: String?
                    let error_description: String?
                    let message: String?
                }
                let parsed = try? JSONDecoder().decode(AuthErrorBody.self, from: response.body)
                let text = parsed?.error_description ?? parsed?.msg ?? parsed?.message
                throw SupabaseError.unauthorized(message: text)
            }
            throw SupabaseREST.error(for: response)
        }

        let normalizedData = normalizeExpiry(in: response.body, now: now)
        let token: SessionToken
        do {
            token = try SessionToken(data: normalizedData, now: now)
        } catch {
            throw SupabaseError.decoding("invalid refreshed session payload")
        }
        return RefreshedSession(token: token, rawJSON: String(decoding: normalizedData, as: UTF8.self))
    }

    private static func normalizeExpiry(in data: Data, now: Date) -> Data {
        guard var object = try? JSONDecoder().decode([String: JSONValue].self, from: data) else { return data }
        if object["expires_at"] == nil, case .number(let expiresIn)? = object["expires_in"] {
            object["expires_at"] = .number(floor(now.timeIntervalSince1970) + expiresIn)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if let reencoded = try? encoder.encode(object) { return reencoded }
        }
        return data
    }
}

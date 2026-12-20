import Foundation

public enum SupabaseError: Error, Hashable, Sendable {
    /// 401: the access token is missing, expired or invalid.
    case unauthorized(message: String?)
    case http(status: Int, code: String?, message: String?)
    case transport(String)
    case decoding(String)
    case invalidResponse
    case invalidURL
}

public struct RulesDocument: Hashable, Sendable {
    public let version: Int
    public let body: JSONValue

    public init(version: Int, body: JSONValue) {
        self.version = version
        self.body = body
    }
}

/// PostgREST over plain HTTP, signed in as the owner. Every table is behind
/// row-level security, so the access token decides what comes back.
public struct SupabaseREST: Sendable {
    public let config: SupabaseConfig
    public let accessToken: String
    private let transport: any HTTPTransport

    public init(config: SupabaseConfig = .public, accessToken: String, transport: any HTTPTransport = URLSessionTransport()) {
        self.config = config
        self.accessToken = accessToken
        self.transport = transport
    }

    public func bodyMetrics(from: LocalDate, to: LocalDate) async throws -> [BodyMetricRow] {
        try await get("body_metrics", [
            ("select", "id,date,weight,unit,notes"),
            ("date", "gte.\(from)"),
            ("date", "lte.\(to)"),
            ("order", "date.asc"),
        ])
    }

    /// A duplicate of these rows' own ids means an earlier try landed and its
    /// reply was lost, so the stored rows are returned as a success.
    public func insertBodyMetrics(_ rows: [BodyMetricInsert]) async throws -> [BodyMetricRow] {
        guard !rows.isEmpty else { return [] }
        let ids = rows.map(\.id)
        do {
            return try await insert("body_metrics", rows)
        } catch let error as SupabaseError {
            let found: [BodyMetricRow] = try await landed(after: error, in: "body_metrics", columns: "id,date,weight,unit,notes", ids: ids)
            guard Set(found.compactMap(\.id)) == Set(ids) else { throw error }
            return found
        }
    }

    /// Windows that share at least one day with `range`.
    public func availability(overlapping range: ClosedRange<LocalDate>) async throws -> [AvailabilityRow] {
        try await get("availability", [
            ("select", "id,starts_on,ends_on,sessions_per_week,max_session_min,reason"),
            ("starts_on", "lte.\(range.upperBound)"),
            ("ends_on", "gte.\(range.lowerBound)"),
            ("order", "starts_on.asc"),
        ])
    }

    public func insertAvailability(_ rows: [AvailabilityInsert]) async throws -> [AvailabilityRow] {
        guard !rows.isEmpty else { return [] }
        let ids = rows.map(\.id)
        do {
            return try await insert("availability", rows)
        } catch let error as SupabaseError {
            let found: [AvailabilityRow] = try await landed(
                after: error, in: "availability", columns: "id,starts_on,ends_on,sessions_per_week,max_session_min,reason", ids: ids
            )
            guard Set(found.map(\.id)) == Set(ids) else { throw error }
            return found
        }
    }

    /// After a `23505`, the rows that already carry these ids. Any other error is
    /// thrown as it is.
    private func landed<Row: Decodable>(after error: SupabaseError, in table: String, columns: String, ids: [String]) async throws -> [Row] {
        guard case .http(_, "23505"?, _) = error else { throw error }
        return try await get(table, [
            ("select", columns),
            ("id", "in.(\(ids.joined(separator: ",")))"),
        ])
    }

    /// The highest version of the rules document, via the `current_documents`
    /// view. nil when none has been saved yet.
    public func latestRules() async throws -> RulesDocument? {
        struct Row: Decodable {
            let version: Int
            let body_json: JSONValue?
        }
        let rows: [Row] = try await get("current_documents", [
            ("select", "version,body_json"),
            ("key", "eq.rules"),
            ("order", "version.desc"),
            ("limit", "1"),
        ])
        guard let row = rows.first, let body = row.body_json else { return nil }
        return RulesDocument(version: row.version, body: body)
    }

    /// The next day of the active block from `rotation_next`, with its slots.
    /// nil when there is no active block or it has no days.
    public func todaySession(today: LocalDate) async throws -> PlanSummary? {
        struct Rotation: Decodable {
            let day_index: Int?
            let day_id: String?
            let day_name: String?
            let warmup_note: String?
        }
        struct Slot: Decodable {
            struct Exercise: Decodable { let name: String }
            let position: Int
            let sets: Int
            let rep_min: Int
            let rep_max: Int
            let rest_s: Int?
            let notes: String?
            let exercise: Exercise?
        }

        let rotation: [Rotation] = try await get("rotation_next", [
            ("select", "day_index,day_id,day_name,warmup_note"),
        ])
        guard let next = rotation.first, let dayID = next.day_id else { return nil }

        let slots: [Slot] = try await get("block_slots", [
            ("select", "position,sets,rep_min,rep_max,rest_s,notes,exercise:exercises(name)"),
            ("day_id", "eq.\(dayID)"),
            ("order", "position.asc"),
        ])
        return PlanSummary(
            date: today,
            dayIndex: next.day_index,
            dayName: next.day_name ?? "",
            warmupNote: next.warmup_note,
            slots: slots.map {
                PlanSlot(
                    position: $0.position,
                    exerciseName: $0.exercise?.name ?? "",
                    sets: $0.sets,
                    repMin: $0.rep_min,
                    repMax: $0.rep_max,
                    restSeconds: $0.rest_s,
                    notes: $0.notes
                )
            }
        )
    }

    func makeRequest(method: String, table: String, query: [(String, String)] = [], body: Data? = nil) throws -> HTTPRequest {
        let endpoint = config.url.appending(path: "rest/v1/\(table)")
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw SupabaseError.invalidURL
        }
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        guard let url = components.url else { throw SupabaseError.invalidURL }

        var headers = [
            "apikey": config.anonKey,
            "Authorization": "Bearer \(accessToken)",
            "Accept": "application/json",
        ]
        if body != nil {
            headers["Content-Type"] = "application/json"
            headers["Prefer"] = "return=representation"
        }
        return HTTPRequest(method: method, url: url, headers: headers, body: body)
    }

    func get<T: Decodable>(_ table: String, _ query: [(String, String)]) async throws -> T {
        try await send(makeRequest(method: "GET", table: table, query: query))
    }

    private func insert<Row: Encodable, T: Decodable>(_ table: String, _ rows: [Row]) async throws -> T {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try await send(makeRequest(method: "POST", table: table, body: try encoder.encode(rows)))
    }

    /// The response to a request that succeeded, undecoded.
    func response(for request: HTTPRequest) async throws -> HTTPResponse {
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
            throw Self.error(for: response)
        }
        return response
    }

    private func send<T: Decodable>(_ request: HTTPRequest) async throws -> T {
        let reply = try await response(for: request)
        do {
            return try JSONDecoder().decode(T.self, from: reply.body)
        } catch {
            throw SupabaseError.decoding(String(describing: error))
        }
    }

    static func error(for response: HTTPResponse) -> SupabaseError {
        struct Body: Decodable {
            let code: String?
            let message: String?
        }
        let body = try? JSONDecoder().decode(Body.self, from: response.body)
        if response.status == 401 {
            return .unauthorized(message: body?.message)
        }
        return .http(status: response.status, code: body?.code, message: body?.message)
    }
}

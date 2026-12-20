import Foundation

/// A PostgREST read: a table or view and its query items, in order.
public struct TableQuery: Sendable {
    public let table: String
    public let items: [(String, String)]

    public init(_ table: String, _ items: [(String, String)]) {
        self.table = table
        self.items = items
    }
}

// What Today and Log read, mirroring `loadFromServer` and `loadSession` in
// store.js. Columns are listed rather than `*`, so a new column never breaks
// decoding and nothing is fetched that no screen shows.
extension TableQuery {
    public static let exercises = TableQuery("exercises", [
        ("select", "id,name,equipment,primary_muscle,secondary_muscles,load_mode,increment,unit,cues,flag"),
        ("order", "name.asc"),
    ])

    public static let activeBlock = TableQuery("blocks", [
        ("select", "id,name,starts_on,created_at"),
        ("status", "eq.active"),
        ("limit", "1"),
    ])

    public static func blockDays(blockID: String) -> TableQuery {
        TableQuery("block_days", [
            ("select", "id,day_index,name,warmup_note"),
            ("block_id", "eq.\(blockID)"),
            ("order", "day_index.asc"),
        ])
    }

    public static func blockSlots(dayIDs: [String]) -> TableQuery {
        TableQuery("block_slots", [
            ("select", "id,day_id,position,exercise_id,sets,rep_min,rep_max,rest_s,non_negotiable,cut_order,notes"),
            ("day_id", "in.(\(dayIDs.joined(separator: ",")))"),
            ("order", "position.asc"),
        ])
    }

    public static let liftState = TableQuery("lift_state", [
        ("select", "exercise_id,primary_muscle,equipment,load_mode,active,last_date,last_weight,last_unit,last_reps,last_full_reps,last_sets,stall_count,floor_miss_count,last_weight_delta"),
    ])

    public static let rotation = TableQuery("rotation_next", [
        ("select", "block_id,day_index,day_id,day_name"),
    ])

    public static let recentSessions = TableQuery("sessions", [
        ("select", SessionRecord.selectColumns),
        ("order", "date.desc"),
        ("limit", "365"),
    ])

    public static let recentJobs = TableQuery("ai_jobs", [
        ("select", "kind,status,instructions,created_at,finished_at"),
        ("order", "created_at.desc"),
        ("limit", "30"),
    ])

    /// Outside the recent jobs, so a run of questions cannot hide the last check-in.
    public static let lastCheckin = TableQuery("ai_jobs", [
        ("select", "kind,status,instructions,created_at,finished_at"),
        ("kind", "eq.checkin"),
        ("status", "eq.done"),
        ("order", "created_at.desc"),
        ("limit", "1"),
    ])

    public static func weeklyVolume(weekStart: LocalDate) -> TableQuery {
        TableQuery("weekly_muscle_volume", [
            ("select", "week_start,muscle,direct_sets,indirect_sets,total_sets"),
            ("week_start", "eq.\(weekStart)"),
        ])
    }

    public static func liftHistory(exerciseID: String) -> TableQuery {
        TableQuery("lift_history", [
            ("select", "session_id,date,exercise_id,set_no,weight,unit,reps,partial"),
            ("exercise_id", "eq.\(exerciseID)"),
            ("order", "date.asc,set_no.asc"),
        ])
    }

    public static let recentBodyMetrics = TableQuery("body_metrics", [
        ("select", "id,date,weight,unit,notes"),
        ("order", "date.desc"),
        ("limit", "120"),
    ])

    public static let bodyTrend = TableQuery("body_trend", [
        ("select", "week_start,avg_weight,unit,entries,rate_3w"),
        ("order", "week_start.desc"),
        ("limit", "26"),
    ])

    public static let trainingRate = TableQuery("training_rate", [
        ("select", "per_week_4w"),
        ("limit", "1"),
    ])

    public static func sessionExercises(sessionID: String) -> TableQuery {
        TableQuery("session_exercises", [
            ("select", SessionExerciseRecord.selectColumns),
            ("session_id", "eq.\(sessionID)"),
            ("order", "position.asc"),
        ])
    }

    public static func sets(sessionExerciseIDs: [String]) -> TableQuery {
        TableQuery("sets", [
            ("select", SetRecord.selectColumns),
            ("session_exercise_id", "in.(\(sessionExerciseIDs.joined(separator: ",")))"),
            ("order", "set_no.asc"),
        ])
    }
}

extension SupabaseREST {
    public func rows<Row: Decodable & Sendable>(_ query: TableQuery) async throws -> [Row] {
        try await get(query.table, query.items)
    }

    /// A session's frozen targets and its logged sets.
    public func sessionDetail(_ session: SessionRecord) async throws -> SessionDetail {
        let exercises: [SessionExerciseRecord] = try await rows(.sessionExercises(sessionID: session.id))
        let sets: [SetRecord] = exercises.isEmpty ? [] : try await rows(.sets(sessionExerciseIDs: exercises.map(\.id)))
        return SessionDetail(session: session, exercises: exercises, sets: sets)
    }

    /// Sends one queued write, as `send` in store.js does. Throws `WriteFailure`,
    /// so the outbox knows whether to keep going.
    ///
    /// An insert refused as a duplicate is checked against its own row ids: a
    /// retry after a lost response looks exactly like that, and is a success.
    public func perform(_ write: PendingWrite) async throws {
        do {
            switch write.action {
            case .insert:
                _ = try await response(for: makeRequest(method: "POST", table: write.table, body: write.body))
            case .update:
                let reply = try await response(for: makeRequest(method: "PATCH", table: write.table, query: target(write), body: write.body))
                if let rows = try? JSONDecoder().decode([JSONValue].self, from: reply.body), rows.isEmpty {
                    throw WriteFailure.rejected("the row to update is not in the database yet")
                }
            case .delete:
                _ = try await response(for: makeRequest(method: "DELETE", table: write.table, query: target(write)))
            }
        } catch let error as SupabaseError {
            if write.action == .insert, case .http(_, "23505"?, let message) = error {
                let landed: Bool
                do {
                    landed = try await alreadyLanded(write)
                } catch let checkError as SupabaseError {
                    switch Self.writeFailure(for: checkError) {
                    case .offline(let reason): throw WriteFailure.offline(reason)
                    case .unauthorized(let reason): throw WriteFailure.unauthorized(reason)
                    default: throw WriteFailure.retryable("could not check for a duplicate")
                    }
                } catch {
                    throw WriteFailure.retryable("could not check for a duplicate")
                }
                if landed { return }
                throw WriteFailure.rejected(message ?? "duplicate row")
            }
            throw Self.writeFailure(for: error)
        }
    }

    /// Based on `classifyError` in store.js, stricter about 4xx: any client
    /// error other than auth, 408 and 429 is rejected whatever its code, so an
    /// unknown code such as 42703 or a trigger's P0001 cannot hold the queue.
    static func writeFailure(for error: SupabaseError) -> WriteFailure {
        switch error {
        case .unauthorized(let message):
            return .unauthorized(message ?? "signed out or token expired")
        case .http(let status, let code, let message):
            let text = message ?? "status \(status)"
            if status == 401 || code == "PGRST301" || code == "PGRST303"
                || text.range(of: #"\bjwt\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return .unauthorized(text)
            }
            if let code {
                let clientCode = code.count == 8 && (code.hasPrefix("PGRST1") || code.hasPrefix("PGRST2"))
                    && code.dropFirst(5).allSatisfy(\.isNumber)
                if code.hasPrefix("22") || code.hasPrefix("23") || clientCode || code == "42501" {
                    return .rejected(text)
                }
            }
            if (400..<500).contains(status), status != 408, status != 429 {
                return .rejected(text)
            }
            return .retryable(text)
        case .transport(let message):
            return .offline(message)
        case .decoding(let message):
            return .retryable(message)
        case .invalidResponse:
            return .retryable("the server sent no HTTP response")
        case .invalidURL:
            return .rejected("the server address is invalid")
        }
    }

    private func target(_ write: PendingWrite) throws -> [(String, String)] {
        guard let id = write.rowIDs.first else { throw WriteFailure.rejected("no row to change") }
        return [("id", "eq.\(id)")]
    }

    private func alreadyLanded(_ write: PendingWrite) async throws -> Bool {
        struct Row: Decodable { let id: String }
        guard !write.rowIDs.isEmpty else { return false }
        let found: [Row] = try await get(write.table, [
            ("select", "id"),
            ("id", "in.(\(write.rowIDs.joined(separator: ",")))"),
        ])
        return Set(write.rowIDs).isSubset(of: found.map(\.id))
    }
}

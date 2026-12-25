import XCTest
@testable import GymCoachCore

private actor ScriptedTransport: HTTPTransport {
    enum Step: Sendable {
        case reply(Int, String)
        case offline
    }

    private(set) var requests: [HTTPRequest] = []
    private var steps: [Step]

    init(_ steps: [Step] = []) {
        self.steps = steps
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        switch steps.isEmpty ? .reply(200, "[]") : steps.removeFirst() {
        case .reply(let status, let body): return HTTPResponse(status: status, body: Data(body.utf8))
        case .offline: throw URLError(.notConnectedToInternet)
        }
    }
}

private let config = SupabaseConfig(url: URL(string: "https://example-ref.supabase.co")!, anonKey: "anon-test-key")

private func client(_ transport: any HTTPTransport) -> SupabaseREST {
    SupabaseREST(config: config, accessToken: "user-test-token", transport: transport)
}

private func query(_ request: HTTPRequest) -> [String] {
    (URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { "\($0.name)=\($0.value ?? "")" }
}

private func text(_ data: Data?) -> String? {
    data.map { String(decoding: $0, as: UTF8.self) }
}

private let setID = "5e7a0c1e-0000-4000-8000-000000000001"
private let sxID = "5e7a0c1e-0000-4000-8000-0000000000a1"

private func setWrite() throws -> PendingWrite {
    try .insert(into: "sets", [SetInsert(id: setID, sessionExerciseID: sxID, setNo: 1, weight: 42.5, unit: .kg, reps: 8)])
}

final class TrainingRESTTests: XCTestCase {
    func testQueriesMirrorTheWebAppsReads() {
        XCTAssertEqual(TableQuery.blockDays(blockID: "b1").table, "block_days")
        XCTAssertEqual(TableQuery.blockDays(blockID: "b1").items.map { "\($0.0)=\($0.1)" },
                       ["select=id,day_index,name,warmup_note", "block_id=eq.b1", "order=day_index.asc"])
        XCTAssertEqual(TableQuery.blockSlots(dayIDs: ["d1", "d2"]).items.map { "\($0.0)=\($0.1)" }, [
            "select=id,day_id,position,exercise_id,sets,rep_min,rep_max,rest_s,non_negotiable,cut_order,notes",
            "day_id=in.(d1,d2)",
            "order=position.asc",
        ])
        XCTAssertEqual(TableQuery.activeBlock.items.map { "\($0.0)=\($0.1)" },
                       ["select=id,name,starts_on,created_at", "status=eq.active", "limit=1"])
        XCTAssertEqual(TableQuery.weeklyVolume(weekStart: Fixture.day("2026-03-02")).items.map { "\($0.0)=\($0.1)" },
                       ["select=week_start,muscle,direct_sets,indirect_sets,total_sets", "week_start=eq.2026-03-02"])
        XCTAssertEqual(TableQuery.lastCheckin.items.map { "\($0.0)=\($0.1)" }.filter { !$0.hasPrefix("select=") },
                       ["kind=eq.checkin", "status=eq.done", "order=created_at.desc", "limit=1"])
    }

    func testSessionDetailReadsExercisesThenTheirSets() async throws {
        let fake = ScriptedTransport([
            .reply(200, #"[{"id":"x2","session_id":"s1","slot_id":"sl2","exercise_id":"e2","position":1,"target_weight":"30.00","target_unit":"kg","target_reps":10,"target_sets":2,"deviation_note":null},{"id":"x1","session_id":"s1","slot_id":"sl1","exercise_id":"e1","position":0,"target_weight":60,"target_unit":"kg","target_reps":6,"target_sets":3,"deviation_note":null}]"#),
            .reply(200, #"[{"id":"t1","session_exercise_id":"x1","set_no":1,"weight":60,"unit":"kg","reps":7,"partial":false,"done":true}]"#),
        ])
        let session = SessionRecord(id: "s1", date: Fixture.day("2026-03-02"))
        let detail = try await client(fake).sessionDetail(session)

        XCTAssertEqual(detail.exercises.map(\.id), ["x1", "x2"])
        XCTAssertEqual(detail.exercises[1].targetWeight, 30)
        XCTAssertEqual(detail.sets, [SetRecord(id: "t1", sessionExerciseID: "x1", setNo: 1, weight: 60, unit: .kg, reps: 7)])

        let requests = await fake.requests
        XCTAssertEqual(requests.map { $0.url.path() }, ["/rest/v1/session_exercises", "/rest/v1/sets"])
        XCTAssertEqual(query(requests[0]).dropFirst().map { $0 }, ["session_id=eq.s1", "order=position.asc"])
        XCTAssertEqual(query(requests[1]).dropFirst().map { $0 }, ["session_exercise_id=in.(x2,x1)", "order=set_no.asc"])
    }

    func testInsertPostsTheQueuedBodyAsIs() async throws {
        let fake = ScriptedTransport([.reply(201, "[]")])
        let write = try setWrite()
        try await client(fake).perform(write)

        let requests = await fake.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url.path(), "/rest/v1/sets")
        XCTAssertEqual(query(request), [])
        XCTAssertEqual(request.headers["Authorization"], "Bearer user-test-token")
        XCTAssertEqual(request.headers["Prefer"], "return=representation")
        XCTAssertEqual(request.body, write.body)
        XCTAssertEqual(
            text(request.body),
            #"[{"done":true,"id":"\#(setID)","partial":false,"reps":8,"session_exercise_id":"\#(sxID)","set_no":1,"unit":"kg","weight":42.5}]"#
        )
    }

    func testUpdateAndDeleteTargetOneRow() async throws {
        let fake = ScriptedTransport([.reply(200, #"[{"id":"t1"}]"#), .reply(204, "")])
        let update = try PendingWrite.update("sets", id: "t1", SetUpdate(weight: nil, unit: .kg, reps: 12))
        try await client(fake).perform(update)
        try await client(fake).perform(.delete(from: "sets", id: "t1"))

        let requests = await fake.requests
        XCTAssertEqual(requests.map(\.method), ["PATCH", "DELETE"])
        XCTAssertEqual(requests.map(query), [["id=eq.t1"], ["id=eq.t1"]])
        XCTAssertEqual(text(requests[0].body), #"{"done":true,"partial":false,"reps":12,"unit":null,"weight":null}"#)
        XCTAssertNil(requests[1].body)
    }

    func testAnUpdateThatMatchesNothingIsRejected() async throws {
        let fake = ScriptedTransport([.reply(200, "[]")])
        let update = try PendingWrite.update("sets", id: "t-missing", SetUpdate(weight: 40, unit: .kg, reps: 8))
        do {
            try await client(fake).perform(update)
            XCTFail("expected an error")
        } catch {
            guard case .rejected = error as? WriteFailure else { return XCTFail("\(error)") }
        }
    }

    func testADuplicateThatAlreadyLandedIsASuccess() async throws {
        let fake = ScriptedTransport([
            .reply(409, #"{"code":"23505","message":"duplicate key value violates unique constraint \"sets_pkey\""}"#),
            .reply(200, #"[{"id":"\#(setID)"}]"#),
        ])
        try await client(fake).perform(try setWrite())

        let requests = await fake.requests
        XCTAssertEqual(requests.map(\.method), ["POST", "GET"])
        XCTAssertEqual(query(requests[1]), ["select=id", "id=in.(\(setID))"])
    }

    func testADuplicateOfAnotherRowIsRejected() async throws {
        let fake = ScriptedTransport([
            .reply(409, #"{"code":"23505","message":"duplicate key value violates unique constraint \"sets_session_exercise_id_set_no_key\""}"#),
            .reply(200, "[]"),
        ])
        do {
            try await client(fake).perform(try setWrite())
            XCTFail("expected an error")
        } catch {
            guard case .rejected(let message) = error as? WriteFailure else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("set_no"))
        }
    }

    func testFailuresAreClassifiedLikeTheWebApp() {
        func kind(_ error: SupabaseError) -> String {
            switch SupabaseREST.writeFailure(for: error) {
            case .rejected: "rejected"
            case .retryable: "retryable"
            case .unauthorized: "unauthorized"
            case .offline: "offline"
            }
        }
        XCTAssertEqual(kind(.unauthorized(message: "JWT expired")), "unauthorized")
        XCTAssertEqual(kind(.http(status: 400, code: "PGRST301", message: nil)), "unauthorized")
        XCTAssertEqual(kind(.http(status: 401, code: nil, message: nil)), "unauthorized")
        XCTAssertEqual(kind(.http(status: 400, code: "23514", message: "violates check constraint")), "rejected")
        XCTAssertEqual(kind(.http(status: 400, code: "22P02", message: "invalid input syntax")), "rejected")
        XCTAssertEqual(kind(.http(status: 400, code: "PGRST204", message: "unknown column")), "rejected")
        XCTAssertEqual(kind(.http(status: 403, code: "42501", message: "row-level security")), "rejected")
        XCTAssertEqual(kind(.http(status: 503, code: nil, message: nil)), "retryable")
        XCTAssertEqual(kind(.http(status: 502, code: "PGRST000", message: "no connection")), "retryable")
        XCTAssertEqual(kind(.transport("offline")), "offline")
    }

    func testAnUnknownClientErrorCodeIsRejectedSoItCannotHoldTheQueue() {
        func kind(_ error: SupabaseError) -> String {
            switch SupabaseREST.writeFailure(for: error) {
            case .rejected: "rejected"
            case .retryable: "retryable"
            case .unauthorized: "unauthorized"
            case .offline: "offline"
            }
        }
        XCTAssertEqual(kind(.http(status: 400, code: "42703", message: "column does not exist")), "rejected")
        XCTAssertEqual(kind(.http(status: 404, code: "42P01", message: "relation does not exist")), "rejected")
        XCTAssertEqual(kind(.http(status: 400, code: "P0001", message: "raised by a trigger")), "rejected")
        XCTAssertEqual(kind(.http(status: 418, code: nil, message: nil)), "rejected")
        XCTAssertEqual(kind(.http(status: 408, code: nil, message: nil)), "retryable")
        XCTAssertEqual(kind(.http(status: 429, code: nil, message: nil)), "retryable")
        XCTAssertEqual(kind(.http(status: 503, code: nil, message: nil)), "retryable")
        XCTAssertEqual(kind(.http(status: 500, code: "XX000", message: "internal")), "retryable")
    }

    func testARetryAfterALostResponseDoesNotDuplicate() async throws {
        let fake = ScriptedTransport([
            .offline,
            .reply(409, #"{"code":"23505","message":"duplicate key value violates unique constraint \"sets_pkey\""}"#),
            .reply(200, #"[{"id":"\#(setID)"}]"#),
        ])
        let rest = client(fake)
        let outbox = Outbox(fileURL: nil)
        try await outbox.enqueue(try setWrite())

        let first = await outbox.flush { try await rest.perform($0) }
        XCTAssertEqual(first, Outbox.FlushResult(sent: 0, failed: 0, kept: 1))
        let second = await outbox.flush { try await rest.perform($0) }
        XCTAssertEqual(second, Outbox.FlushResult(sent: 1, failed: 0, kept: 0))

        let requests = await fake.requests
        XCTAssertEqual(requests.map(\.method), ["POST", "POST", "GET"])
        XCTAssertEqual(requests[0].body, requests[1].body)
        let remaining = await outbox.count
        XCTAssertEqual(remaining, 0)
    }

    func testSessionExerciseDeviationEncodesSkippedAndNull() throws {
        let skip = try PendingWrite.update("session_exercises", id: sxID, SessionExerciseDeviation(deviationNote: SessionExerciseRecord.skippedNote))
        let unskip = try PendingWrite.update("session_exercises", id: sxID, SessionExerciseDeviation(deviationNote: nil))
        XCTAssertEqual(text(skip.body), #"{"deviation_note":"skipped"}"#)
        XCTAssertEqual(text(unskip.body), #"{"deviation_note":null}"#)
    }

    func testSupabaseAuthRefreshesSessionAndNormalizesExpiresAt() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let body = #"{"access_token":"new-access","refresh_token":"new-refresh","expires_in":3600,"token_type":"bearer","user":{"id":"user-1"}}"#
        let fake = ScriptedTransport([.reply(200, body)])
        let refreshed = try await SupabaseAuth.refreshSession(
            config: config,
            refreshToken: "old-refresh",
            transport: fake,
            now: now
        )

        XCTAssertEqual(refreshed.token.accessToken, "new-access")
        XCTAssertEqual(refreshed.token.refreshToken, "new-refresh")
        XCTAssertEqual(refreshed.token.userID, "user-1")
        XCTAssertEqual(refreshed.token.expiresAt, now.addingTimeInterval(3600))
        XCTAssertTrue(refreshed.rawJSON.contains("\"expires_at\""))

        let requests = await fake.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url.path(), "/auth/v1/token")
        XCTAssertEqual(query(request), ["grant_type=refresh_token"])
        XCTAssertEqual(request.headers["apikey"], "anon-test-key")
    }
}

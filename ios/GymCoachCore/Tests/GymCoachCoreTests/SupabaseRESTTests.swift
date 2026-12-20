import XCTest
@testable import GymCoachCore

private actor FakeTransport: HTTPTransport {
    private(set) var requests: [HTTPRequest] = []
    private var responses: [HTTPResponse]

    init(_ responses: [HTTPResponse] = []) {
        self.responses = responses
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        return responses.isEmpty ? HTTPResponse(status: 200, body: Data("[]".utf8)) : responses.removeFirst()
    }
}

private struct OfflineTransport: HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        throw URLError(.notConnectedToInternet)
    }
}

private func ok(_ json: String, status: Int = 200) -> HTTPResponse {
    HTTPResponse(status: status, body: Data(json.utf8))
}

final class SupabaseRESTTests: XCTestCase {
    private let config = SupabaseConfig(url: URL(string: "https://example-ref.supabase.co")!, anonKey: "anon-test-key")

    private func client(_ transport: any HTTPTransport) -> SupabaseREST {
        SupabaseREST(config: config, accessToken: "user-test-token", transport: transport)
    }

    private func only(_ fake: FakeTransport, line: UInt = #line) async throws -> HTTPRequest {
        let requests = await fake.requests
        XCTAssertEqual(requests.count, 1, line: line)
        return try XCTUnwrap(requests.first, line: line)
    }

    private func query(_ request: HTTPRequest) -> [String] {
        (URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { "\($0.name)=\($0.value ?? "")" }
    }

    private func body(_ request: HTTPRequest) -> String? {
        request.body.map { String(decoding: $0, as: UTF8.self) }
    }

    private func assertReadHeaders(_ request: HTTPRequest, line: UInt = #line) {
        XCTAssertEqual(request.headers["apikey"], "anon-test-key", line: line)
        XCTAssertEqual(request.headers["Authorization"], "Bearer user-test-token", line: line)
        XCTAssertNil(request.headers["Prefer"], line: line)
        XCTAssertNil(request.body, line: line)
    }

    private func assertInsertHeaders(_ request: HTTPRequest, line: UInt = #line) {
        XCTAssertEqual(request.method, "POST", line: line)
        XCTAssertEqual(request.headers["apikey"], "anon-test-key", line: line)
        XCTAssertEqual(request.headers["Authorization"], "Bearer user-test-token", line: line)
        XCTAssertEqual(request.headers["Content-Type"], "application/json", line: line)
        XCTAssertEqual(request.headers["Prefer"], "return=representation", line: line)
    }

    func testBodyMetricsRequestAndDecoding() async throws {
        let fake = FakeTransport([ok(#"[{"id":"b1","date":"2026-03-02","weight":71.5,"unit":"kg","notes":null}]"#)])
        let rows = try await client(fake).bodyMetrics(from: Fixture.day("2026-03-01"), to: Fixture.day("2026-03-07"))
        XCTAssertEqual(rows, [BodyMetricRow(id: "b1", date: Fixture.day("2026-03-02"), weight: 71.5, unit: .kg)])

        let request = try await only(fake)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.url.host(), "example-ref.supabase.co")
        XCTAssertEqual(request.url.path(), "/rest/v1/body_metrics")
        XCTAssertEqual(query(request), [
            "select=id,date,weight,unit,notes",
            "date=gte.2026-03-01",
            "date=lte.2026-03-07",
            "order=date.asc",
        ])
        assertReadHeaders(request)
    }

    func testInsertBodyMetrics() async throws {
        let fake = FakeTransport([ok(#"[{"id":"b9","date":"2026-03-04","weight":70.9,"unit":"kg","notes":null}]"#, status: 201)])
        let rows = try await client(fake).insertBodyMetrics([BodyMetricInsert(date: Fixture.day("2026-03-04"), weight: 70.9, unit: .kg, id: "00000000-0000-4000-8000-00000000f001")])
        XCTAssertEqual(rows.map(\.id), ["b9"])

        let request = try await only(fake)
        XCTAssertEqual(request.url.path(), "/rest/v1/body_metrics")
        XCTAssertEqual(query(request), [])
        assertInsertHeaders(request)
        XCTAssertEqual(body(request), #"[{"date":"2026-03-04","id":"00000000-0000-4000-8000-00000000f001","notes":null,"unit":"kg","weight":70.9}]"#)
    }

    func testAWeighInThatAlreadyLandedIsASuccessAndAddsNoRow() async throws {
        let stored = #"[{"id":"00000000-0000-4000-8000-00000000f001","date":"2031-06-04","weight":81.3,"unit":"kg","notes":null}]"#
        let fake = FakeTransport([
            ok(#"{"code":"23505","message":"duplicate key value violates unique constraint \"body_metrics_pkey\""}"#, status: 409),
            ok(stored),
        ])
        let insert = BodyMetricInsert(date: Fixture.day("2031-06-04"), weight: 81.3, unit: .kg, id: "00000000-0000-4000-8000-00000000f001")
        let rows = try await client(fake).insertBodyMetrics([insert])
        XCTAssertEqual(rows.map(\.id), ["00000000-0000-4000-8000-00000000f001"])

        let requests = await fake.requests
        XCTAssertEqual(requests.map(\.method), ["POST", "GET"])
        XCTAssertEqual(query(requests[1]), ["select=id,date,weight,unit,notes", "id=in.(00000000-0000-4000-8000-00000000f001)"])
    }

    func testADuplicateOfADifferentWeighInStillFails() async {
        let fake = FakeTransport([
            ok(#"{"code":"23505","message":"duplicate key value violates unique constraint"}"#, status: 409),
            ok("[]"),
        ])
        let insert = BodyMetricInsert(date: Fixture.day("2031-06-04"), weight: 81.3, unit: .kg, id: "00000000-0000-4000-8000-00000000f001")
        do {
            _ = try await client(fake).insertBodyMetrics([insert])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SupabaseError, .http(status: 409, code: "23505", message: "duplicate key value violates unique constraint"))
        }
        let methods = await fake.requests.map(\.method)
        XCTAssertEqual(methods, ["POST", "GET"])
    }

    func testEmptyInsertsSendNothing() async throws {
        let fake = FakeTransport()
        let metrics = try await client(fake).insertBodyMetrics([])
        let windows = try await client(fake).insertAvailability([])
        XCTAssertEqual(metrics, [])
        XCTAssertEqual(windows, [])
        let count = await fake.requests.count
        XCTAssertEqual(count, 0)
    }

    func testAvailabilityOverlapping() async throws {
        let fake = FakeTransport()
        _ = try await client(fake).availability(overlapping: Fixture.day("2026-03-02")...Fixture.day("2026-03-15"))
        let request = try await only(fake)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.url.path(), "/rest/v1/availability")
        XCTAssertEqual(query(request), [
            "select=id,starts_on,ends_on,sessions_per_week,max_session_min,reason",
            "starts_on=lte.2026-03-15",
            "ends_on=gte.2026-03-02",
            "order=starts_on.asc",
        ])
        assertReadHeaders(request)
    }

    func testInsertAvailability() async throws {
        let fake = FakeTransport([ok(#"[{"id":"a1","starts_on":"2026-03-04","ends_on":"2026-03-04","sessions_per_week":null,"max_session_min":null,"reason":"Exam"}]"#, status: 201)])
        let insert = try AvailabilityInsert(startsOn: Fixture.day("2026-03-04"), endsOn: Fixture.day("2026-03-04"), sessionsPerWeek: nil, maxSessionMin: nil, reason: "Exam", id: "00000000-0000-4000-8000-00000000f101")
        let rows = try await client(fake).insertAvailability([insert])
        XCTAssertEqual(rows.map(\.id), ["a1"])

        let request = try await only(fake)
        XCTAssertEqual(request.url.path(), "/rest/v1/availability")
        assertInsertHeaders(request)
        XCTAssertEqual(
            body(request),
            #"[{"ends_on":"2026-03-04","id":"00000000-0000-4000-8000-00000000f101","max_session_min":null,"reason":"Exam","sessions_per_week":null,"starts_on":"2026-03-04"}]"#
        )
    }

    func testAnAvailabilityWindowThatAlreadyLandedIsASuccessAndAddsNoRow() async throws {
        let stored = #"[{"id":"00000000-0000-4000-8000-00000000f101","starts_on":"2031-06-09","ends_on":"2031-06-12","sessions_per_week":null,"max_session_min":null,"reason":"Fabricated trip"}]"#
        let fake = FakeTransport([
            ok(#"{"code":"23505","message":"duplicate key value violates unique constraint \"availability_pkey\""}"#, status: 409),
            ok(stored),
        ])
        let insert = try AvailabilityInsert(
            startsOn: Fixture.day("2031-06-09"), endsOn: Fixture.day("2031-06-12"),
            sessionsPerWeek: nil, maxSessionMin: nil, reason: "Fabricated trip", id: "00000000-0000-4000-8000-00000000f101"
        )
        let rows = try await client(fake).insertAvailability([insert])
        XCTAssertEqual(rows.map(\.id), ["00000000-0000-4000-8000-00000000f101"])
        let methods = await fake.requests.map(\.method)
        XCTAssertEqual(methods, ["POST", "GET"])
    }

    func testLatestRulesReadsCurrentDocuments() async throws {
        let fake = FakeTransport([ok(#"[{"version":3,"body_json":{"example":{"flag":true}}}]"#)])
        let rules = try await client(fake).latestRules()
        XCTAssertEqual(rules?.version, 3)
        XCTAssertEqual(rules?.body["example"]?["flag"], .bool(true))

        let request = try await only(fake)
        XCTAssertEqual(request.url.path(), "/rest/v1/current_documents")
        XCTAssertEqual(query(request), ["select=version,body_json", "key=eq.rules", "order=version.desc", "limit=1"])
        assertReadHeaders(request)
    }

    func testLatestRulesIsNilWithNoDocument() async throws {
        let rules = try await client(FakeTransport()).latestRules()
        XCTAssertNil(rules)
    }

    func testTodaySessionReadsRotationThenSlots() async throws {
        let fake = FakeTransport([
            ok(#"[{"day_index":1,"day_id":"day-2","day_name":"Lower A","warmup_note":null}]"#),
            ok(#"[{"position":0,"sets":3,"rep_min":6,"rep_max":10,"rest_s":120,"notes":null,"exercise":{"name":"Back squat"}},{"position":1,"sets":2,"rep_min":10,"rep_max":15,"rest_s":60,"notes":"slow lowering","exercise":{"name":"Leg curl"}}]"#),
        ])
        let plan = try await client(fake).todaySession(today: Fixture.day("2026-03-02"))
        XCTAssertEqual(plan, PlanSummary(
            date: Fixture.day("2026-03-02"),
            dayIndex: 1,
            dayName: "Lower A",
            warmupNote: nil,
            slots: [
                PlanSlot(position: 0, exerciseName: "Back squat", sets: 3, repMin: 6, repMax: 10, restSeconds: 120),
                PlanSlot(position: 1, exerciseName: "Leg curl", sets: 2, repMin: 10, repMax: 15, restSeconds: 60, notes: "slow lowering"),
            ]
        ))

        let requests = await fake.requests
        XCTAssertEqual(requests.map(\.method), ["GET", "GET"])
        XCTAssertEqual(requests.map { $0.url.path() }, ["/rest/v1/rotation_next", "/rest/v1/block_slots"])
        XCTAssertEqual(query(requests[0]), ["select=day_index,day_id,day_name,warmup_note"])
        XCTAssertEqual(query(requests[1]), [
            "select=position,sets,rep_min,rep_max,rest_s,notes,exercise:exercises(name)",
            "day_id=eq.day-2",
            "order=position.asc",
        ])
        requests.forEach { assertReadHeaders($0) }
    }

    func testTodaySessionIsNilWithoutAnActiveDay() async throws {
        let none = FakeTransport([ok("[]")])
        let noPlan = try await client(none).todaySession(today: Fixture.day("2026-03-02"))
        XCTAssertNil(noPlan)
        let noneCount = await none.requests.count
        XCTAssertEqual(noneCount, 1)

        let empty = FakeTransport([ok(#"[{"day_index":null,"day_id":null,"day_name":null,"warmup_note":null}]"#)])
        let emptyPlan = try await client(empty).todaySession(today: Fixture.day("2026-03-02"))
        XCTAssertNil(emptyPlan)
    }

    func testUnauthorizedMapsToTypedError() async {
        let fake = FakeTransport([ok(#"{"code":"PGRST301","message":"JWT expired"}"#, status: 401)])
        do {
            _ = try await client(fake).latestRules()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SupabaseError, .unauthorized(message: "JWT expired"))
        }
    }

    func testHTTPErrorCarriesStatusAndCode() async {
        let fake = FakeTransport([ok(#"{"code":"23514","message":"violates check constraint","details":null,"hint":null}"#, status: 400)])
        do {
            _ = try await client(fake).insertBodyMetrics([BodyMetricInsert(date: Fixture.day("2026-03-04"), weight: 70.9, unit: .kg)])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SupabaseError, .http(status: 400, code: "23514", message: "violates check constraint"))
        }
    }

    func testHTTPErrorWithoutJSONBody() async {
        let fake = FakeTransport([ok("Bad Gateway", status: 502)])
        do {
            _ = try await client(fake).latestRules()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SupabaseError, .http(status: 502, code: nil, message: nil))
        }
    }

    func testTransportAndDecodingErrors() async {
        do {
            _ = try await client(OfflineTransport()).latestRules()
            XCTFail("expected an error")
        } catch {
            guard case .transport = error as? SupabaseError else { return XCTFail("got \(error)") }
        }

        do {
            _ = try await client(FakeTransport([ok(#"{"not":"an array"}"#)])).latestRules()
            XCTFail("expected an error")
        } catch {
            guard case .decoding = error as? SupabaseError else { return XCTFail("got \(error)") }
        }
    }
}

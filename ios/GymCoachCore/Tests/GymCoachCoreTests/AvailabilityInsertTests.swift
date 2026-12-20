import XCTest
@testable import GymCoachCore

final class AvailabilityInsertTests: XCTestCase {
    private func window(
        _ kind: ProposedWindow.Kind = .noTraining,
        start: String = "2026-03-04",
        end: String = "2026-03-06",
        sessions: Double? = nil,
        maxMin: Int? = nil
    ) -> ProposedWindow {
        ProposedWindow(
            kind: kind,
            startsOn: Fixture.day(start),
            endsOn: Fixture.day(end),
            sessionsPerWeek: sessions,
            maxSessionMin: maxMin,
            reason: "Exam week",
            sourceEventTitles: ["Exam week"]
        )
    }

    private func assertError(_ expected: AvailabilityInsertError, _ make: () throws -> AvailabilityInsert, line: UInt = #line) {
        XCTAssertThrowsError(try make(), line: line) { error in
            XCTAssertEqual(error as? AvailabilityInsertError, expected, line: line)
        }
    }

    func testNoTrainingWindowEncodesSnakeCaseWithNullsAndNoUserID() throws {
        let insert = try AvailabilityInsert(confirmed: window(), id: "00000000-0000-4000-8000-00000000f101")
        XCTAssertEqual(
            try Fixture.json(insert),
            #"{"ends_on":"2026-03-06","id":"00000000-0000-4000-8000-00000000f101","max_session_min":null,"reason":"Exam week","sessions_per_week":null,"starts_on":"2026-03-04"}"#
        )
    }

    func testConfirmedBusyWindowWithOwnerCap() throws {
        let insert = try AvailabilityInsert(confirmed: window(.busy, sessions: 2.5, maxMin: 45), id: "00000000-0000-4000-8000-00000000f101")
        XCTAssertEqual(
            try Fixture.json(insert),
            #"{"ends_on":"2026-03-06","id":"00000000-0000-4000-8000-00000000f101","max_session_min":45,"reason":"Exam week","sessions_per_week":2.5,"starts_on":"2026-03-04"}"#
        )
    }

    func testBusyWindowWithoutCapIsRejected() {
        assertError(.busyWindowNeedsSessionCap) { try AvailabilityInsert(confirmed: self.window(.busy)) }
    }

    func testEndsBeforeStart() {
        assertError(.endsBeforeStart(startsOn: Fixture.day("2026-03-06"), endsOn: Fixture.day("2026-03-05"))) {
            try AvailabilityInsert(confirmed: self.window(start: "2026-03-06", end: "2026-03-05"))
        }
        XCTAssertNoThrow(try AvailabilityInsert(confirmed: window(start: "2026-03-06", end: "2026-03-06")))
    }

    func testSessionsPerWeekRange() {
        assertError(.sessionsPerWeekOutOfRange(14.5)) { try AvailabilityInsert(confirmed: self.window(sessions: 14.5)) }
        assertError(.sessionsPerWeekOutOfRange(-1)) { try AvailabilityInsert(confirmed: self.window(sessions: -1)) }
        XCTAssertThrowsError(try AvailabilityInsert(confirmed: window(sessions: .nan)))
        XCTAssertNoThrow(try AvailabilityInsert(confirmed: window(sessions: 0)))
        XCTAssertNoThrow(try AvailabilityInsert(confirmed: window(sessions: 14)))
    }

    func testMaxSessionMinRange() {
        assertError(.maxSessionMinOutOfRange(0)) { try AvailabilityInsert(confirmed: self.window(maxMin: 0)) }
        assertError(.maxSessionMinOutOfRange(301)) { try AvailabilityInsert(confirmed: self.window(maxMin: 301)) }
        XCTAssertNoThrow(try AvailabilityInsert(confirmed: window(maxMin: 1)))
        XCTAssertNoThrow(try AvailabilityInsert(confirmed: window(maxMin: 300)))
    }

    func testRowDecodesNumericAsNumberOrString() throws {
        let json = #"[{"id":"a1","starts_on":"2026-03-04","ends_on":"2026-03-06","sessions_per_week":"1.5","max_session_min":null,"reason":"Travel"},{"id":"a2","starts_on":"2026-03-09","ends_on":"2026-03-09","sessions_per_week":null,"max_session_min":30,"reason":"Exam"}]"#
        let rows = try JSONDecoder().decode([AvailabilityRow].self, from: Data(json.utf8))
        XCTAssertEqual(rows.map(\.sessionsPerWeek), [1.5, nil])
        XCTAssertEqual(rows.map(\.maxSessionMin), [nil, 30])
    }
}

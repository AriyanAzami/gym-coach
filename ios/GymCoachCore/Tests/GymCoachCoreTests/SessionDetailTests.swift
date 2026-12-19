import XCTest
@testable import GymCoachCore

private func json(_ data: Data?) throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(with: XCTUnwrap(data))
    return try XCTUnwrap(object as? [String: Any])
}

private func rows(_ data: Data?) throws -> [[String: Any]] {
    let object = try JSONSerialization.jsonObject(with: XCTUnwrap(data))
    return try XCTUnwrap(object as? [[String: Any]])
}

final class SessionDetailTests: XCTestCase {
    private let day = Fixture.day("2026-03-02")

    private func started() throws -> (SessionDetail, PendingWrite) {
        let session = SessionRecord(id: "s1", date: day, blockID: "b1", dayIndex: 0)
        let exercises = try PendingWrite.insert(into: "session_exercises", [
            SessionExerciseInsert(id: "x2", sessionID: "s1", slotID: "sl2", exerciseID: "e2", position: 1,
                                  targetWeight: nil, targetUnit: .kg, targetReps: 12, targetSets: 2),
            SessionExerciseInsert(id: "x1", sessionID: "s1", slotID: "sl1", exerciseID: "e1", position: 0,
                                  targetWeight: 60, targetUnit: .kg, targetReps: 6, targetSets: 3),
        ])
        var detail = SessionDetail(session: session)
        detail.apply(exercises)
        return (detail, exercises)
    }

    func testStartWritesMirrorTheWebShapes() throws {
        let session = try PendingWrite.insert(into: "sessions", [SessionInsert(id: "s1", date: day, blockID: "b1", dayIndex: 2)])
        XCTAssertEqual(try rows(session.body).first?.keys.sorted(), ["block_id", "date", "day_index", "id", "kind", "status"])
        XCTAssertEqual(try rows(session.body).first?["status"] as? String, "planned")
        XCTAssertEqual(try rows(session.body).first?["date"] as? String, "2026-03-02")

        let (_, exercises) = try started()
        let bodies = try rows(exercises.body)
        XCTAssertEqual(bodies.map { $0.keys.sorted() }.first, [
            "exercise_id", "id", "position", "session_id", "slot_id", "target_reps", "target_sets", "target_unit", "target_weight",
        ])
        XCTAssertTrue(bodies[0]["target_weight"] is NSNull)
        XCTAssertTrue(bodies[0]["target_unit"] is NSNull, "a target with no weight has no unit")
        XCTAssertEqual(exercises.rowIDs, ["x2", "x1"])
    }

    func testFinishWritesEveryColumnIncludingNulls() throws {
        let finish = SessionFinish(status: "done", durationMin: 52, calories: 310, totalCalories: nil, avgHR: 121, peakHR: 160,
                                   effort: 7, hrZones: nil, pain: "none", notes: nil)
        let body = try json(PendingWrite.update("sessions", id: "s1", finish).body)
        XCTAssertEqual(body.keys.sorted(), [
            "avg_hr", "calories", "duration_min", "effort_1_10", "hr_zones", "notes", "pain", "peak_hr", "status", "total_calories",
        ])
        XCTAssertTrue(body["total_calories"] is NSNull)
        XCTAssertEqual(body["effort_1_10"] as? Int, 7)
    }

    func testZonesKeepScreenshotsAlreadyAttached() {
        let existing: JSONValue = .object(["raw": .string("z1:3"), "shots": .array([.string("u/s1/a.jpg"), .string("u/s1/a.jpg")])])
        XCTAssertEqual(SessionFinish.hrZones(text: " z2:12 z3:20 ", existing: existing),
                       .object(["raw": .string("z2:12 z3:20"), "shots": .array([.string("u/s1/a.jpg")])]))
        XCTAssertEqual(SessionFinish.hrZones(text: "", existing: existing), .object(["shots": .array([.string("u/s1/a.jpg")])]))
        XCTAssertNil(SessionFinish.hrZones(text: "  ", existing: nil))
    }

    func testInsertsUpdatesAndDeletesAreLaidOver() throws {
        var (detail, _) = try started()
        XCTAssertEqual(detail.exercises.map(\.id), ["x1", "x2"])

        let set = SetInsert(id: "t1", sessionExerciseID: "x1", setNo: 1, weight: 60, unit: .kg, reps: 6)
        detail.apply(try .insert(into: "sets", [set]))
        detail.apply(try .insert(into: "sets", [set]))
        XCTAssertEqual(detail.sets(of: "x1"), [SetRecord(id: "t1", sessionExerciseID: "x1", setNo: 1, weight: 60, unit: .kg, reps: 6)])

        detail.apply(try .update("sets", id: "t1", SetUpdate(weight: 62.5, unit: .kg, reps: 5)))
        XCTAssertEqual(detail.sets.first?.weight, 62.5)
        XCTAssertEqual(detail.sets.first?.reps, 5)

        detail.apply(.delete(from: "sets", id: "t1"))
        XCTAssertEqual(detail.sets, [])
    }

    func testRowsOfAnotherSessionAreIgnored() throws {
        var (detail, _) = try started()
        detail.apply(try .insert(into: "session_exercises", [
            SessionExerciseInsert(id: "x9", sessionID: "s-other", slotID: nil, exerciseID: "e1", position: 0,
                                  targetWeight: 50, targetUnit: .kg, targetReps: 8, targetSets: 3),
        ]))
        detail.apply(try .insert(into: "sets", [SetInsert(id: "t9", sessionExerciseID: "x9", setNo: 1, weight: 50, unit: .kg, reps: 8)]))
        XCTAssertEqual(detail.exercises.map(\.id), ["x1", "x2"])
        XCTAssertEqual(detail.sets, [])
    }

    func testAQueuedSessionAndItsFinishAreLaidOverTheList() throws {
        var sessions = [SessionRecord(id: "s0", date: Fixture.day("2026-02-27"), status: "done")]
        let insert = try PendingWrite.insert(into: "sessions", [SessionInsert(id: "s1", date: day, blockID: "b1", dayIndex: 1)],
                                             queuedAt: Fixture.instant("2026-03-02T17:30:00Z"))
        SessionRecord.apply(insert, to: &sessions)
        SessionRecord.apply(insert, to: &sessions)
        XCTAssertEqual(sessions.map(\.id), ["s1", "s0"])
        XCTAssertTrue(sessions[0].isOpen)
        XCTAssertEqual(sessions[0].createdAt, "2026-03-02T17:30:00Z")

        let finish = SessionFinish(status: "partial", durationMin: 40, calories: nil, totalCalories: nil, avgHR: nil, peakHR: nil,
                                   effort: 8, hrZones: nil, pain: "none", notes: "short on time")
        SessionRecord.apply(try .update("sessions", id: "s1", finish), to: &sessions)
        XCTAssertEqual(sessions[0].status, "partial")
        XCTAssertEqual(sessions[0].effort, 8)
        XCTAssertTrue(sessions[0].isOpen)

        SessionRecord.apply(try .update("sessions", id: "s1", ["status": "skipped"]), to: &sessions)
        XCTAssertEqual(sessions[0].status, "skipped")
        XCTAssertFalse(sessions[0].isOpen)
    }

    func testTimestampsParseWithAnyFraction() {
        let expected = Date(timeIntervalSince1970: 1_772_440_200)
        XCTAssertEqual(Timestamp.parse("2026-03-02T08:30:00Z"), expected)
        XCTAssertEqual(Timestamp.parse("2026-03-02T08:30:00.123456+00:00"), expected)
        XCTAssertEqual(Timestamp.parse("2026-03-02T10:30:00.5+02:00"), expected)
        XCTAssertNil(Timestamp.parse(nil))
        XCTAssertNil(Timestamp.parse("not a time"))
    }
}

import Foundation
import XCTest
@testable import GymCoachCore

final class WatchMessageTests: XCTestCase {
    private let plan = PlanSummary(
        date: Fixture.day("2026-03-02"),
        dayIndex: 0,
        dayName: "Upper A",
        warmupNote: "Band pull-aparts",
        slots: [
            PlanSlot(
                position: 0,
                exerciseName: "Bench press",
                sets: 3,
                repMin: 6,
                repMax: 10,
                restSeconds: 150,
                notes: "pause on chest",
                targetLoad: 60,
                targetUnit: .kg,
                slotID: "slot-1",
                exerciseID: "ex-1",
                targetReps: 8,
                perHand: false,
                doCues: ["arch upper back", "pause on chest"],
                dontCues: ["left shoulder: stop at 8"]
            ),
            PlanSlot(
                position: 1,
                exerciseName: "Incline dumbbell press",
                sets: 2,
                repMin: 8,
                repMax: 12,
                restSeconds: 90,
                targetLoad: 22,
                targetUnit: .kg,
                slotID: "slot-2",
                exerciseID: "ex-2",
                targetReps: 10,
                perHand: true,
                doCues: ["control lowering"],
                dontCues: ["lengthen_rest"]
            ),
        ],
        sessionWarnings: ["Deload due: 2 lifts stalled."],
        blockID: "block-1",
        sessionID: "session-1"
    )

    private let workout = WorkoutSummary(
        durationMin: 41.2,
        activeCalories: 280,
        totalCalories: 350,
        avgHR: 118,
        peakHR: 152,
        effort1to10: 6,
        zoneMinutes: [1: 5, 2: 20, 3: 9]
    )

    private lazy var completedSession = WatchSessionSummary(
        id: "00000000-0000-4000-8000-000000000099",
        date: Fixture.day("2026-03-02"),
        dayIndex: 0,
        dayName: "Upper A",
        startedAt: Fixture.instant("2026-03-02T17:00:00Z"),
        endedAt: Fixture.instant("2026-03-02T17:42:00Z"),
        completedSets: [
            WatchCompletedSet(
                id: "00000000-0000-4000-8000-000000000101",
                slotPosition: 0,
                slotID: "slot-1",
                exerciseID: "ex-1",
                exerciseName: "Bench press",
                setNumber: 1,
                weight: 60,
                unit: .kg,
                reps: 8,
                partial: false,
                completedAt: Fixture.instant("2026-03-02T17:05:00Z")
            ),
            WatchCompletedSet(
                id: "00000000-0000-4000-8000-000000000102",
                slotPosition: 1,
                slotID: "slot-2",
                exerciseID: "ex-2",
                exerciseName: "Dip",
                setNumber: 1,
                weight: nil,
                unit: .kg,
                reps: 10,
                partial: false,
                completedAt: Fixture.instant("2026-03-02T17:15:00Z")
            ),
        ],
        workout: workout,
        sessionID: "session-1"
    )

    func testRoundTripThroughData() throws {
        let messages: [WatchMessage] = [
            .todayPlan(plan),
            .sessionCompleted(completedSession),
            .sessionAcknowledged("00000000-0000-4000-8000-000000000099"),
            .requestPlan,
        ]
        for message in messages {
            XCTAssertEqual(try WatchMessage(data: message.encoded()), message)
        }
    }

    func testRoundTripThroughDictionary() throws {
        let messages: [WatchMessage] = [
            .todayPlan(plan),
            .sessionCompleted(completedSession),
            .sessionAcknowledged("00000000-0000-4000-8000-000000000099"),
            .requestPlan,
        ]
        for message in messages {
            let dictionary = try message.dictionary()
            XCTAssertTrue(dictionary[WatchMessage.payloadKey] is Data)
            XCTAssertEqual(try WatchMessage(dictionary: dictionary), message)
        }
    }

    func testTheUnusedWorkoutFinishedMessageIsGone() throws {
        let workoutJSON = String(decoding: try JSONEncoder().encode(workout), as: UTF8.self)
        let old = Data(#"{"type":"workoutFinished","workout":\#(workoutJSON)}"#.utf8)
        XCTAssertThrowsError(try WatchMessage(data: old))
    }

    func testWireFormat() throws {
        XCTAssertEqual(String(decoding: try WatchMessage.requestPlan.encoded(), as: UTF8.self), #"{"type":"requestPlan"}"#)
        let planJSON = String(decoding: try WatchMessage.todayPlan(plan).encoded(), as: UTF8.self)
        XCTAssertTrue(planJSON.contains(#""type":"todayPlan""#))
        XCTAssertTrue(planJSON.contains(#""date":"2026-03-02""#))
        XCTAssertTrue(planJSON.contains(#""perHand":true"#))
        XCTAssertTrue(planJSON.contains(#""doCues":["arch upper back","pause on chest"]"#))
        XCTAssertTrue(planJSON.contains(#""dontCues":["left shoulder: stop at 8"]"#))
        XCTAssertTrue(planJSON.contains(#""sessionWarnings":["Deload due: 2 lifts stalled."]"#))

        let sessionJSON = String(decoding: try WatchMessage.sessionCompleted(completedSession).encoded(), as: UTF8.self)
        XCTAssertTrue(sessionJSON.contains(#""type":"sessionCompleted""#))
        XCTAssertTrue(sessionJSON.contains(#""id":"00000000-0000-4000-8000-000000000099""#))
        XCTAssertTrue(sessionJSON.contains(#""sessionID":"session-1""#))

        let ackJSON = String(decoding: try WatchMessage.sessionAcknowledged("sum-42").encoded(), as: UTF8.self)
        XCTAssertEqual(ackJSON, #"{"summaryID":"sum-42","type":"sessionAcknowledged"}"#)
    }

    func testLegacyPlanPayloadDecodesWithSafeDefaults() throws {
        let legacyJSON = """
        {
          "type": "todayPlan",
          "plan": {
            "date": "2026-03-02",
            "dayIndex": 0,
            "dayName": "Upper A",
            "slots": [
              {
                "position": 0,
                "exerciseName": "Bench press",
                "sets": 3,
                "repMin": 6,
                "repMax": 10
              }
            ]
          }
        }
        """
        let decoded = try WatchMessage(data: Data(legacyJSON.utf8))
        guard case .todayPlan(let decodedPlan) = decoded else { return XCTFail("expected todayPlan") }
        XCTAssertEqual(decodedPlan.sessionWarnings, [])
        XCTAssertNil(decodedPlan.blockID)
        XCTAssertNil(decodedPlan.sessionID)
        let slot = try XCTUnwrap(decodedPlan.slots.first)
        XCTAssertFalse(slot.perHand)
        XCTAssertEqual(slot.doCues, [])
        XCTAssertEqual(slot.dontCues, [])
        XCTAssertEqual(slot.resolvedTargetReps, 6)
    }

    func testCompletedSetDropsUnitWhenWeightIsNil() {
        let set = WatchCompletedSet(
            id: "set-1",
            slotPosition: 0,
            exerciseName: "Pull-up",
            setNumber: 1,
            weight: nil,
            unit: .kg,
            reps: 8,
            completedAt: Fixture.instant("2026-03-02T17:15:00Z")
        )
        XCTAssertNil(set.unit)
    }

    func testExercisesQueryIncludesCues() {
        let select = TableQuery.exercises.items.first { $0.0 == "select" }?.1 ?? ""
        XCTAssertTrue(select.split(separator: ",").contains("cues"))
        XCTAssertTrue(select.split(separator: ",").contains("flag"))
    }

    func testMissingOrUnknownPayloadThrows() {
        XCTAssertThrowsError(try WatchMessage(dictionary: [:]))
        XCTAssertThrowsError(try WatchMessage(data: Data(#"{"type":"somethingElse"}"#.utf8)))
    }

    func testLegacySessionCompletedPayloadDecodesWithoutSessionID() throws {
        var withoutSessionID = completedSession
        withoutSessionID.sessionID = nil
        let encoded = try WatchMessage.sessionCompleted(withoutSessionID).encoded()
        let decoded = try WatchMessage(data: encoded)
        guard case .sessionCompleted(let summary) = decoded else {
            return XCTFail("expected sessionCompleted")
        }
        XCTAssertNil(summary.sessionID)
        XCTAssertEqual(summary.id, completedSession.id)
    }

    func testPendingSummaryStorePersistsDeduplicatesAndClearsOnAck() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appending(path: "watch-pending-\(UUID().uuidString)")
            .appending(path: "pending-summaries.json")
        let store = WatchPendingSummaryStore(fileURL: fileURL)

        XCTAssertEqual(store.load(), [])

        let first = completedSession
        var second = completedSession
        second.id = "00000000-0000-4000-8000-000000000100"

        try store.save(first)
        try store.save(first)
        XCTAssertEqual(store.load().map(\.id), [first.id])
        XCTAssertTrue(store.contains(first.id))

        try store.save(second)
        let reloaded = WatchPendingSummaryStore(fileURL: fileURL)
        XCTAssertEqual(reloaded.load().map(\.id), [first.id, second.id])

        try reloaded.acknowledge(first.id)
        XCTAssertFalse(reloaded.contains(first.id))
        XCTAssertEqual(reloaded.load().map(\.id), [second.id])

        try reloaded.acknowledge("nonexistent")
        XCTAssertEqual(reloaded.load().map(\.id), [second.id])

        try reloaded.acknowledge(second.id)
        XCTAssertEqual(WatchPendingSummaryStore(fileURL: fileURL).load(), [])
    }

    func testPlanSummaryIsForTodayChecksLocalDate() {
        let utc = TimeZone(identifier: "UTC")!
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let lateUTC = Fixture.instant("2026-03-02T23:30:00Z")

        XCTAssertTrue(plan.isForToday(now: lateUTC, timeZone: utc))
        XCTAssertFalse(plan.isForToday(now: lateUTC, timeZone: tokyo))

        var yesterdayPlan = plan
        yesterdayPlan.date = Fixture.day("2026-03-01")
        XCTAssertFalse(yesterdayPlan.isForToday(now: lateUTC, timeZone: utc))
    }

    func testWatchRestScheduleEvaluatesWarningAndCompletionFromEndsAt() {
        let start = Fixture.instant("2026-03-02T17:00:00Z")
        let endsAt = start.addingTimeInterval(90)
        var schedule = WatchRestSchedule(totalSeconds: 90, endsAt: endsAt)

        XCTAssertEqual(
            schedule.evaluate(at: start.addingTimeInterval(20)),
            .waitForWarning(secondsUntilWarning: 60)
        )
        XCTAssertEqual(
            schedule.evaluate(at: start.addingTimeInterval(82)),
            .playWarning(remainingSeconds: 8)
        )

        schedule.warningPlayed = true
        XCTAssertEqual(
            schedule.evaluate(at: start.addingTimeInterval(82)),
            .waitForEnd(remainingSeconds: 8)
        )
        XCTAssertEqual(
            schedule.evaluate(at: start.addingTimeInterval(95)),
            .finished(playHaptic: true)
        )
        XCTAssertEqual(
            schedule.evaluate(at: start.addingTimeInterval(180)),
            .finished(playHaptic: false)
        )

        let shortRest = WatchRestSchedule(totalSeconds: 10, endsAt: start.addingTimeInterval(10))
        XCTAssertEqual(
            shortRest.evaluate(at: start.addingTimeInterval(2)),
            .waitForEnd(remainingSeconds: 8)
        )
    }
}

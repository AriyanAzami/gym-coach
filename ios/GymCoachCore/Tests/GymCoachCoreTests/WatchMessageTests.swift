import XCTest
@testable import GymCoachCore

final class WatchMessageTests: XCTestCase {
    private let plan = PlanSummary(
        date: Fixture.day("2026-03-02"),
        dayIndex: 0,
        dayName: "Upper A",
        warmupNote: "Band pull-aparts",
        slots: [PlanSlot(position: 0, exerciseName: "Bench press", sets: 3, repMin: 6, repMax: 10, restSeconds: 150, targetLoad: 60, targetUnit: .kg)]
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

    func testRoundTripThroughData() throws {
        for message in [WatchMessage.todayPlan(plan), .workoutFinished(workout), .requestPlan] {
            XCTAssertEqual(try WatchMessage(data: message.encoded()), message)
        }
    }

    func testRoundTripThroughDictionary() throws {
        for message in [WatchMessage.todayPlan(plan), .workoutFinished(workout), .requestPlan] {
            let dictionary = try message.dictionary()
            XCTAssertTrue(dictionary[WatchMessage.payloadKey] is Data)
            XCTAssertEqual(try WatchMessage(dictionary: dictionary), message)
        }
    }

    func testWireFormat() throws {
        XCTAssertEqual(String(decoding: try WatchMessage.requestPlan.encoded(), as: UTF8.self), #"{"type":"requestPlan"}"#)
        let json = String(decoding: try WatchMessage.todayPlan(plan).encoded(), as: UTF8.self)
        XCTAssertTrue(json.contains(#""type":"todayPlan""#))
        XCTAssertTrue(json.contains(#""date":"2026-03-02""#))
    }

    func testMissingOrUnknownPayloadThrows() {
        XCTAssertThrowsError(try WatchMessage(dictionary: [:]))
        XCTAssertThrowsError(try WatchMessage(data: Data(#"{"type":"somethingElse"}"#.utf8)))
    }
}

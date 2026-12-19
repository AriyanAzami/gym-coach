import Foundation
import XCTest
@testable import GymCoachCore

final class RestActivityAttributesTests: XCTestCase {
    func testContentStateCodableRoundTripAndFormatting() throws {
        let start = Date(timeIntervalSince1970: 1_772_472_600)
        let end = start.addingTimeInterval(120)
        let state = RestActivityAttributes.ContentState(
            exerciseName: "Bench press",
            setNumber: 2,
            totalSets: 3,
            nextWeight: 62.5,
            nextUnit: .kg,
            nextReps: 8,
            perHand: false,
            startedAt: start,
            endsAt: end
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(RestActivityAttributes.ContentState.self, from: data)
        XCTAssertEqual(decoded, state)
        XCTAssertEqual(decoded.setProgressText, "Set 2 of 3")
        XCTAssertEqual(decoded.compactSetText, "2/3")
        XCTAssertEqual(decoded.nextTargetText, "62.5 kg × 8")
        XCTAssertEqual(decoded.timerInterval, start...end)
    }

    func testInvertedTimerIntervalClampsSafely() {
        let now = Date(timeIntervalSince1970: 1_772_472_600)
        let state = RestActivityAttributes.ContentState(
            exerciseName: "Row",
            setNumber: 0,
            totalSets: 0,
            nextWeight: nil,
            nextUnit: nil,
            nextReps: 10,
            startedAt: now,
            endsAt: now.addingTimeInterval(-5)
        )
        XCTAssertEqual(state.timerInterval, now...now)
        XCTAssertNil(state.setProgressText)
        XCTAssertEqual(state.nextTargetText, "10 reps")
    }

    func testProgressRecordsDecodeNumericStringsAndNumbers() throws {
        let liftJSON = #"[{"session_id":"s1","date":"2026-03-02","exercise_id":"ex-1","set_no":1,"weight":"62.5","unit":"kg","reps":8,"partial":false}]"#
        let liftRows = try JSONDecoder().decode([LiftHistoryRow].self, from: Data(liftJSON.utf8))
        XCTAssertEqual(liftRows.count, 1)
        XCTAssertEqual(liftRows[0].weight, 62.5)
        XCTAssertEqual(liftRows[0].unit, .kg)

        let trendJSON = #"[{"week_start":"2026-03-02","avg_weight":"74.2","unit":"kg","entries":4,"rate_3w":"0.18"}]"#
        let trendRows = try JSONDecoder().decode([BodyTrendRow].self, from: Data(trendJSON.utf8))
        XCTAssertEqual(trendRows.first?.avgWeight, 74.2)
        XCTAssertEqual(trendRows.first?.rate3w, 0.18)

        let volJSON = #"[{"week_start":"2026-03-02","muscle":"chest","direct_sets":"6","indirect_sets":"2.5","total_sets":"8.5"}]"#
        let volRows = try JSONDecoder().decode([WeeklyVolumeRow].self, from: Data(volJSON.utf8))
        XCTAssertEqual(volRows.first?.directSets, 6)
        XCTAssertEqual(volRows.first?.indirectSets, 2.5)
        XCTAssertEqual(volRows.first?.totalSets, 8.5)
    }
}

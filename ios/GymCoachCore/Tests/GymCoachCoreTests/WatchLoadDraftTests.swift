import Foundation
import XCTest
@testable import GymCoachCore

final class WatchLoadDraftTests: XCTestCase {
    private let slot = PlanSlot(
        position: 0,
        exerciseName: "Front squat",
        sets: 3,
        repMin: 5,
        repMax: 8,
        targetLoad: 62.5,
        targetUnit: .kg,
        slotID: "slot-7",
        exerciseID: "ex-7",
        targetReps: 6,
        loadStep: 2.5
    )

    func testEditedWeightReachesTheSummaryWithTheSlotUnit() throws {
        var load = WatchLoadDraft(slot: slot)
        load.adjust(by: -3)
        let set = WatchCompletedSet(
            id: "00000000-0000-4000-8000-000000000301",
            slot: slot,
            setNumber: 1,
            reps: 6,
            load: load,
            completedAt: Fixture.instant("2031-04-02T18:05:00Z")
        )
        let summary = WatchSessionSummary(
            id: "00000000-0000-4000-8000-000000000300",
            date: Fixture.day("2031-04-02"),
            dayName: "Legs B",
            startedAt: Fixture.instant("2031-04-02T18:00:00Z"),
            endedAt: Fixture.instant("2031-04-02T18:40:00Z"),
            completedSets: [set],
            workout: WorkoutSummary(
                durationMin: 40,
                activeCalories: nil,
                totalCalories: nil,
                avgHR: nil,
                peakHR: nil,
                effort1to10: nil,
                zoneMinutes: [:]
            )
        )

        let decoded = try JSONDecoder().decode(WatchSessionSummary.self, from: JSONEncoder().encode(summary))
        XCTAssertEqual(decoded.completedSets.first?.weight, 55)
        XCTAssertEqual(decoded.completedSets.first?.unit, .kg)
        XCTAssertEqual(decoded.completedSets.first?.reps, 6)
    }

    func testDefaultsToTheTarget() {
        let load = WatchLoadDraft(slot: slot)
        XCTAssertEqual(load.weight, 62.5)
        XCTAssertEqual(load.unit, .kg)
        XCTAssertFalse(load.isEdited)
        XCTAssertTrue(load.isAdjustable)
    }

    func testStepsByTheSlotIncrementAndStopsAtZero() {
        var light = slot
        light.targetLoad = 6
        light.loadStep = 2.5
        var load = WatchLoadDraft(slot: light)
        load.adjust(by: 1)
        XCTAssertEqual(load.weight, 8.5)
        load.adjust(by: -10)
        XCTAssertEqual(load.weight, 1)
        XCTAssertGreaterThanOrEqual(load.weight ?? -1, 0)
    }

    func testAConvertedStepMultipleCanStepAllTheWayToZero() {
        var pounds = slot
        pounds.targetLoad = 34.05
        pounds.loadStep = 2.27
        var load = WatchLoadDraft(slot: pounds)
        XCTAssertEqual(load.lowestSteps, -15)
        load.adjust(by: -20)
        XCTAssertEqual(load.weight, 0)
    }

    func testANegativeOrNonFiniteTargetIsTreatedAsNoWeight() {
        var negative = slot
        negative.targetLoad = -5
        let fromNegative = WatchLoadDraft(slot: negative)
        XCTAssertNil(fromNegative.weight)
        XCTAssertNil(fromNegative.unit)
        XCTAssertFalse(fromNegative.isAdjustable)
        XCTAssertEqual(fromNegative.lowestSteps, 0)

        var infinite = slot
        infinite.targetLoad = .infinity
        XCTAssertNil(WatchLoadDraft(slot: infinite).weight)
    }

    func testRepeatedConvertedStepsDoNotDrift() {
        var pounds = slot
        pounds.targetLoad = 40
        pounds.loadStep = 2.27
        var load = WatchLoadDraft(slot: pounds)
        for _ in 0..<3 { load.adjust(by: 1) }
        XCTAssertEqual(load.weight, 46.81)
    }

    func testWithoutAStepTheWeightStaysAtTheTarget() {
        var noStep = slot
        noStep.loadStep = nil
        var load = WatchLoadDraft(slot: noStep)
        load.adjust(by: 2)
        XCTAssertFalse(load.isAdjustable)
        XCTAssertEqual(load.weight, 62.5)
    }

    func testBodyweightSlotHasNoWeightOrUnit() {
        var bodyweight = slot
        bodyweight.targetLoad = nil
        let load = WatchLoadDraft(slot: bodyweight)
        XCTAssertNil(load.weight)
        XCTAssertNil(load.unit)
        XCTAssertFalse(load.isAdjustable)
    }

    func testPlanSlotFromAnOlderPhoneStillDecodes() throws {
        let json = #"{"position":0,"exerciseName":"Row","sets":3,"repMin":8,"repMax":12,"targetLoad":30,"targetUnit":"kg"}"#
        let decoded = try JSONDecoder().decode(PlanSlot.self, from: Data(json.utf8))
        XCTAssertNil(decoded.loadStep)
        XCTAssertEqual(decoded.targetLoad, 30)
    }

    func testLoadStepRoundTrips() throws {
        let decoded = try JSONDecoder().decode(PlanSlot.self, from: JSONEncoder().encode(slot))
        XCTAssertEqual(decoded.loadStep, 2.5)
    }
}

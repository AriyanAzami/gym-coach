import GymCoachCore
import XCTest
@testable import GymCoach

// Each case repeats a case from test/engine-*.test.mjs with the same inputs and
// the same expected output, run through the bundled engine.js in JavaScriptCore.
// All numbers are fabricated.

private typealias E = CoachEngine

private func json(_ text: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

private let unitRules = json("""
{ "progression": { "increments": { "barbell": 5, "dumbbell": 5, "machine": 10, "cable": 5 }, "increment_unit": "lb" } }
""")

private func targetRules(partialsCount: Bool = false, backoffFraction: Double? = nil) -> JSONValue {
    let backoff = backoffFraction.map { #", "backoff": { "below_min_fraction": \#($0), "label": "backed off" }"# } ?? ""
    return json("""
    {
      "units": { "weight": "lb", "body": "kg" },
      "progression": {
        "scheme": "double",
        "increments": { "barbell": 5, "dumbbell": 5, "machine": 10, "cable": 5 },
        "increment_unit": "lb",
        "most_recent_entry_decides": true,
        "partials_count": \(partialsCount)\(backoff)
      },
      "stall": { "sessions_to_trigger": 3, "interventions": ["move_earlier", "lengthen_rest", "add_set", "change_variation"] },
      "session": { "rest_s": { "compound": 120, "isolation": 60 } },
      "opener": { "policy": "conservative", "label": "first exposure", "fraction_of_similar": 0.7 }
    }
    """)
}

private let pressSlot = E.Slot(id: "s-0", dayId: "day-0", position: 0, exerciseId: "ex-press", sets: 3, repMin: 8, repMax: 10, restS: 120)
private let press = E.Exercise(id: "ex-press", name: "Chest press", equipment: "machine", primaryMuscle: "chest")

private func exposure(
    _ weight: Double?, _ fullReps: [Int?], unit: WeightUnit = .lb, lastReps: [Int?]? = nil,
    stallCount: Int = 0, exerciseId: String = "ex-press"
) -> E.LiftState {
    E.LiftState(
        exerciseId: exerciseId, lastWeight: weight, lastUnit: unit, lastReps: lastReps ?? fullReps,
        lastFullReps: fullReps, lastSets: fullReps.count, lastDate: LocalDate("2026-10-28"), stallCount: stallCount
    )
}

private func similarLift(_ id: String, muscle: String = "chest", equipment: String = "machine", mode: E.LoadMode = .total,
                     weight: Double, unit: WeightUnit = .lb, date: String) -> E.LiftState {
    E.LiftState(exerciseId: id, primaryMuscle: muscle, equipment: equipment, loadMode: mode,
                lastWeight: weight, lastUnit: unit, lastDate: LocalDate(date))
}

final class CoachEngineParityTests: XCTestCase {
    private var engine: CoachEngine!

    override func setUpWithError() throws {
        engine = try CoachEngine()
    }

    private func target(_ state: E.LiftState?, rules: JSONValue = targetRules(), exercise: E.Exercise = press,
                        slot: E.Slot = pressSlot, similar: [E.LiftState] = []) throws -> E.Target {
        try engine.nextTarget(slot: slot, exercise: exercise, state: state, similar: similar, rules: rules)
    }

    // MARK: engine-units.test.mjs

    func testToUnit() throws {
        XCTAssertEqual(try engine.toUnit(100, from: .lb, to: .kg), 45.36)
        XCTAssertEqual(try engine.toUnit(45.36, from: .kg, to: .lb), 100)
        XCTAssertEqual(try engine.toUnit(137.5, from: .lb, to: .lb), 137.5)
    }

    func testAddIncrement() throws {
        XCTAssertEqual(try engine.adding(.init(value: 5, unit: .lb), to: .init(value: 100, unit: .kg)), .init(value: 102.27, unit: .kg))
        XCTAssertEqual(try engine.adding(.init(value: 5, unit: .lb), to: .init(value: 135, unit: .lb)), .init(value: 140, unit: .lb))
        XCTAssertEqual(try engine.adding(.init(value: 5, unit: .lb), to: .init(value: nil, unit: .lb)), .init(value: nil, unit: .lb))
        XCTAssertEqual(try engine.adding(.init(value: 5, unit: .lb), to: .init(value: 60, unit: .kg)), .init(value: 62.27, unit: .kg))
    }

    func testIncrementFor() throws {
        let own = E.Exercise(id: "a", name: "a", equipment: "barbell", increment: 2.5, unit: .kg)
        XCTAssertEqual(try engine.increment(for: own, rules: unitRules), .init(value: 2.5, unit: .kg))
        let machine = E.Exercise(id: "b", name: "b", equipment: "machine")
        XCTAssertEqual(try engine.increment(for: machine, rules: unitRules), .init(value: 10, unit: .lb))
    }

    func testIncrementForUnknownEquipmentThrowsTheEngineError() {
        let sandbag = E.Exercise(id: "c", name: "c", equipment: "sandbag")
        XCTAssertThrowsError(try engine.increment(for: sandbag, rules: unitRules)) { error in
            guard case .javaScript(let message) = error as? CoachEngine.Failure else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("sandbag"), message)
        }
        let barbell = E.Exercise(id: "d", name: "d", equipment: "barbell")
        XCTAssertThrowsError(try engine.increment(for: barbell, rules: json(#"{ "progression": {} }"#)))
    }

    // MARK: engine-target.test.mjs

    func testDoubleProgression() throws {
        let cleared = try target(exposure(100, [10, 10, 10]))
        XCTAssertEqual(cleared.weight, 110)
        XCTAssertEqual(cleared.unit, .lb)
        XCTAssertEqual(cleared.reps, 8)
        XCTAssertEqual(cleared.sets, 3)

        let inside = try target(exposure(100, [8, 8, 8]))
        XCTAssertEqual(inside.weight, 100)
        XCTAssertEqual(inside.reps, 9)

        let oneShort = try target(exposure(100, [10, 10, 9]))
        XCTAssertEqual(oneShort.weight, 100)
        XCTAssertEqual(oneShort.reps, 10)

        XCTAssertEqual(try target(exposure(100, [10, 10])).weight, 100)
    }

    func testPartials() throws {
        let partial = exposure(100, [10, 10], lastReps: [10, 10, 10])
        let strict = try target(partial)
        XCTAssertEqual(strict.weight, 100)
        XCTAssertEqual(strict.reps, 10)

        let loose = try target(partial, rules: targetRules(partialsCount: true))
        XCTAssertEqual(loose.weight, 110)
        XCTAssertEqual(loose.reps, 8)

        let onlyPartials = try target(exposure(100, [], lastReps: [9, 9, 9]))
        XCTAssertEqual(onlyPartials.weight, 100)
        XCTAssertEqual(onlyPartials.reps, 8)
    }

    func testStallLabels() throws {
        XCTAssertEqual(try target(exposure(100, [8, 8, 8], stallCount: 3)).label, "move_earlier")
        XCTAssertEqual(try target(exposure(100, [8, 8, 8], stallCount: 4)).label, "lengthen_rest")
        XCTAssertEqual(try target(exposure(100, [8, 8, 8], stallCount: 99)).label, "change_variation")
        XCTAssertNil(try target(exposure(100, [8, 8, 8], stallCount: 2)).label)
    }

    func testOpenerFromSimilarLifts() throws {
        let one = try target(nil, similar: [similarLift("ex-other", weight: 100, date: "2026-10-20")])
        XCTAssertEqual(one.weight, 70)
        XCTAssertEqual(one.unit, .lb)
        XCTAssertEqual(one.reps, 8)
        XCTAssertEqual(one.label, "first exposure")

        let recent = try target(nil, similar: [
            similarLift("a", weight: 200, date: "2026-09-01"),
            similarLift("b", weight: 100, date: "2026-10-20"),
        ])
        XCTAssertEqual(recent.weight, 70)

        let unrelated = try target(nil, similar: [
            similarLift("a", muscle: "back", weight: 100, date: "2026-10-20"),
            similarLift("b", equipment: "barbell", weight: 100, date: "2026-10-21"),
        ])
        XCTAssertNil(unrelated.weight)
        XCTAssertEqual(unrelated.label, "first exposure")

        let nothing = try target(nil)
        XCTAssertNil(nothing.weight)
        XCTAssertEqual(nothing.unit, .lb)
        XCTAssertNil(nothing.lastLogged)

        let empty = E.LiftState(exerciseId: press.id, stallCount: 0)
        XCTAssertEqual(try target(empty).label, "first exposure")
    }

    func testPerHandLoads() throws {
        let dumbbell = E.Exercise(id: "ex-db", name: "Chest press", equipment: "dumbbell", primaryMuscle: "chest", loadMode: .perHand)
        let total = similarLift("a", equipment: "dumbbell", weight: 100, date: "2026-10-20")
        XCTAssertNil(try target(nil, exercise: dumbbell, similar: [total]).weight)

        let t = try target(exposure(30, [10, 10, 10], exerciseId: "ex-db"), exercise: dumbbell)
        XCTAssertTrue(t.perHand)
        XCTAssertEqual(t.weight, 35)
        XCTAssertFalse(try target(exposure(100, [10, 10, 10])).perHand)
    }

    func testClearedBodyweightHoldsAtTheTop() throws {
        let bodyweight = E.Exercise(id: "ex-bw", name: "Dip", equipment: "bodyweight", primaryMuscle: "chest")
        let t = try target(exposure(nil, [10, 10, 10], exerciseId: "ex-bw"), exercise: bodyweight)
        XCTAssertNil(t.weight)
        XCTAssertEqual(t.reps, 10)
    }

    func testLastLoggedAndSlotDetailsTravel() throws {
        let t = try target(exposure(100, [10, 10, 10]))
        XCTAssertEqual(t.lastLogged, E.LastLogged(weight: 100, unit: .lb, reps: [10, 10, 10], date: LocalDate("2026-10-28"), sets: 3))

        var flagged = press
        flagged.flag = "shoulder: stop at 8"
        var detailed = pressSlot
        detailed.nonNegotiable = true
        detailed.cutOrder = 2
        detailed.notes = "slow eccentric"
        let d = try target(exposure(100, [8, 8, 8]), exercise: flagged, slot: detailed)
        XCTAssertEqual(d.restS, 120)
        XCTAssertTrue(d.nonNegotiable)
        XCTAssertEqual(d.cutOrder, 2)
        XCTAssertEqual(d.notes, "slow eccentric")
        XCTAssertEqual(d.flag, "shoulder: stop at 8")
    }

    func testOpenerRoundsDownToALoadableWeight() throws {
        func bar(increment: Double? = nil, unit: WeightUnit? = nil, equipment: String = "barbell") -> E.Exercise {
            E.Exercise(id: "ex-new", name: "ex-new", equipment: equipment, primaryMuscle: "chest", increment: increment, unit: unit)
        }
        func sibling(_ weight: Double, _ unit: WeightUnit = .lb, equipment: String = "barbell") -> E.LiftState {
            similarLift("ex-sib", equipment: equipment, weight: weight, unit: unit, date: "2026-10-01")
        }
        let noHistory = E.LiftState(exerciseId: "ex-new")

        let plain = try target(noHistory, exercise: bar(), similar: [sibling(135)])
        XCTAssertEqual(plain.weight, 90)
        XCTAssertEqual(plain.unit, .lb)
        XCTAssertEqual(try target(noHistory, exercise: bar(increment: 2.5, unit: .lb), similar: [sibling(135)]).weight, 92.5)
        XCTAssertEqual(try target(noHistory, exercise: bar(increment: 2, unit: .kg), similar: [sibling(100, .kg)]).weight, 70)

        let converted = try target(noHistory, exercise: bar(increment: 2.5, unit: .kg), similar: [sibling(200)])
        XCTAssertEqual(converted.unit, .lb)
        XCTAssertLessThanOrEqual(try XCTUnwrap(converted.weight), 140)

        XCTAssertEqual(try target(noHistory, exercise: bar(), similar: [sibling(5)]).weight, 5)
        XCTAssertEqual(try target(noHistory, exercise: bar(equipment: "sled"), similar: [sibling(135, equipment: "sled")]).weight, 94.5)
    }

    func testBackoff() throws {
        let rules = targetRules(backoffFraction: 0.5)
        let dropped = try target(exposure(100, [6, 6, 8]), rules: rules)
        XCTAssertEqual(dropped.weight, 90)
        XCTAssertEqual(dropped.reps, 8)
        XCTAssertEqual(dropped.label, "backed off")

        let held = try target(exposure(100, [8, 8, 6]), rules: rules)
        XCTAssertEqual(held.weight, 100)
        XCTAssertNil(held.label)

        let absent = try target(exposure(100, [6, 6, 6]))
        XCTAssertEqual(absent.weight, 100)
        XCTAssertNil(absent.label)

        let overStall = try target(exposure(100, [5, 5, 5], stallCount: 3), rules: rules)
        XCTAssertEqual(overStall.label, "backed off")
        XCTAssertEqual(overStall.weight, 90)

        let kilograms = try target(exposure(50, [6, 6, 6], unit: .kg), rules: rules)
        XCTAssertEqual(kilograms.unit, .kg)
        XCTAssertEqual(kilograms.weight, 45.46)

        let floor = try target(exposure(15, [6, 6, 6]), rules: rules)
        XCTAssertEqual(floor.weight, 15)
        XCTAssertEqual(floor.label, "backed off")

        let partial = exposure(100, [8, 8, nil], lastReps: [8, 8, 3])
        XCTAssertEqual(try target(partial, rules: targetRules(backoffFraction: 1)).weight, 100)
    }

    // MARK: engine-plan.test.mjs

    private let planRules = json("""
    {
      "units": { "weight": "lb", "body": "kg" },
      "progression": { "scheme": "double", "increments": { "barbell": 5, "machine": 10, "cable": 5 }, "increment_unit": "lb", "most_recent_entry_decides": true, "partials_count": false },
      "stall": { "sessions_to_trigger": 3, "interventions": ["move_earlier"] },
      "session": { "rest_s": { "compound": 120, "isolation": 60 } },
      "opener": { "policy": "conservative", "label": "first exposure", "fraction_of_similar": 0.7 }
    }
    """)
    private let day = E.Day(id: "day-1", dayIndex: 0, name: "Push", warmupNote: "Bike five minutes")
    private let planExercises = [
        E.Exercise(id: "ex-1", name: "Bench press", equipment: "barbell", primaryMuscle: "chest", secondaryMuscles: ["shoulders", "arms"]),
        E.Exercise(id: "ex-2", name: "Cable fly", equipment: "cable", primaryMuscle: "chest"),
        E.Exercise(id: "ex-3", name: "Lateral raise", equipment: "cable", primaryMuscle: "shoulders", loadMode: .perHand, flag: "left shoulder: stop at 8"),
    ]
    private let planSlots = [
        E.Slot(id: "s-2", dayId: "day-1", position: 1, exerciseId: "ex-2", sets: 3, repMin: 10, repMax: 12, cutOrder: 1),
        E.Slot(id: "s-1", dayId: "day-1", position: 0, exerciseId: "ex-1", sets: 3, repMin: 5, repMax: 8, restS: 180, nonNegotiable: true, notes: "belt on"),
        E.Slot(id: "s-3", dayId: "day-1", position: 2, exerciseId: "ex-3", sets: 2, repMin: 12, repMax: 15, cutOrder: 2),
    ]
    private let planStates = [
        E.LiftState(exerciseId: "ex-1", primaryMuscle: "chest", equipment: "barbell", loadMode: .total, lastWeight: 185, lastUnit: .lb,
                    lastReps: [8, 8, 8], lastFullReps: [8, 8, 8], lastSets: 3, lastDate: LocalDate("2026-10-30"), stallCount: 0),
        E.LiftState(exerciseId: "ex-2", primaryMuscle: "chest", equipment: "cable", loadMode: .total, lastWeight: 40, lastUnit: .lb,
                    lastReps: [12, 12, 11], lastFullReps: [12, 12, 11], lastSets: 3, lastDate: LocalDate("2026-10-30"), stallCount: 0),
        E.LiftState(exerciseId: "ex-3", primaryMuscle: "shoulders", equipment: "cable", loadMode: .perHand, stallCount: 0),
    ]

    private func plan(slots: [E.Slot]? = nil, exercises: [E.Exercise]? = nil) throws -> E.DayPlan {
        try engine.plan(day: day, slots: slots ?? planSlots, exercises: exercises ?? planExercises,
                        states: planStates, rules: planRules)
    }

    func testPlanForDay() throws {
        let p = try plan()
        XCTAssertEqual(p.exercises.map(\.name), ["Bench press", "Cable fly", "Lateral raise"])
        XCTAssertEqual(p.dayName, "Push")
        XCTAssertEqual(p.warmupNote, "Bike five minutes")
        XCTAssertNil(p.reason)

        let bench = p.exercises[0], fly = p.exercises[1], raise = p.exercises[2]
        XCTAssertEqual(bench.weight, 190)
        XCTAssertEqual(bench.reps, 5)
        XCTAssertEqual(bench.sets, 3)
        XCTAssertEqual(fly.weight, 40)
        XCTAssertEqual(fly.reps, 12)

        XCTAssertEqual(p.flags, [E.PlanFlag(exercise: "Lateral raise", flag: "left shoulder: stop at 8")])
        XCTAssertEqual(p.exercises.map(\.nonNegotiable), [true, false, false])
        XCTAssertEqual(p.exercises.map(\.cutOrder), [nil, 1, 2])
        XCTAssertEqual(p.exercises.map(\.restS), [180, 60, 60])

        XCTAssertEqual(raise.label, "first exposure")
        XCTAssertNil(raise.weight)
        XCTAssertTrue(raise.perHand)
        XCTAssertEqual(bench.lastLogged?.weight, 185)
        XCTAssertEqual(bench.lastLogged?.reps, [8, 8, 8])
    }

    func testPlanRestFallsBackToTheCompoundRest() throws {
        let noRest = planSlots.map { slot -> E.Slot in
            var copy = slot
            if copy.position == 0 { copy.restS = nil }
            return copy
        }
        XCTAssertEqual(try plan(slots: noRest).exercises[0].restS, 120)
    }

    func testPlanReasons() throws {
        let noSlots = try plan(slots: [])
        XCTAssertTrue(noSlots.exercises.isEmpty)
        XCTAssertEqual(noSlots.reason, "this day has no exercises yet")

        let noDay = try engine.plan(day: nil, slots: [], exercises: planExercises, states: planStates, rules: planRules)
        XCTAssertTrue(noDay.exercises.isEmpty)
        XCTAssertEqual(noDay.reason, "no day to plan")

        let missing = try plan(exercises: planExercises.filter { $0.id != "ex-2" })
        XCTAssertEqual(missing.exercises.count, 2)
        XCTAssertEqual(missing.reason, "1 slot(s) point at an unknown exercise")

        let otherDay = E.Slot(id: "s-9", dayId: "day-2", position: 0, exerciseId: "ex-1", sets: 3, repMin: 5, repMax: 8, restS: 180)
        XCTAssertEqual(try plan(slots: planSlots + [otherDay]).exercises.count, 3)
    }

    func testRestForSlot() throws {
        let rules = targetRules()
        let compound = E.Exercise(id: "a", name: "a", equipment: "barbell", secondaryMuscles: ["shoulders"])
        let isolation = E.Exercise(id: "b", name: "b", equipment: "cable")
        var own = pressSlot
        own.restS = 150
        var none = pressSlot
        none.restS = nil
        XCTAssertEqual(try engine.rest(for: own, exercise: isolation, rules: rules), 150)
        XCTAssertEqual(try engine.rest(for: none, exercise: compound, rules: rules), 120)
        XCTAssertEqual(try engine.rest(for: nil, exercise: isolation, rules: rules), 60)
        XCTAssertNil(try engine.rest(for: none, exercise: isolation, rules: json("{}")))
    }

    // MARK: engine-dates.test.mjs

    func testNextDayIndex() throws {
        XCTAssertEqual(try engine.nextDayIndex(lastCompleteIndex: 0, dayCount: 3), 1)
        XCTAssertEqual(try engine.nextDayIndex(lastCompleteIndex: 2, dayCount: 3), 0)
        XCTAssertEqual(try engine.nextDayIndex(lastCompleteIndex: nil, dayCount: 3), 0)
        XCTAssertNil(try engine.nextDayIndex(lastCompleteIndex: nil, dayCount: 0))
        XCTAssertNil(try engine.nextDayIndex(lastCompleteIndex: 2, dayCount: 0))
        XCTAssertEqual(try engine.nextDayIndex(lastCompleteIndex: 9, dayCount: 3), 1)
    }

    func testSessionComplete() throws {
        let rules = json(#"{ "rotation": { "complete_fraction": 0.6, "gap_flag_days": 10 } }"#)
        XCTAssertTrue(try engine.sessionComplete(slotCount: 3, loggedSlotPositions: [0, 1, 2], rules: rules))
        XCTAssertFalse(try engine.sessionComplete(slotCount: 3, loggedSlotPositions: [1, 2], rules: rules))
        XCTAssertTrue(try engine.sessionComplete(slotCount: 3, loggedSlotPositions: [0, 1], rules: rules))
        XCTAssertFalse(try engine.sessionComplete(slotCount: 3, loggedSlotPositions: [0], rules: rules))
        let strict = json(#"{ "rotation": { "complete_fraction": 0.9 } }"#)
        XCTAssertFalse(try engine.sessionComplete(slotCount: 3, loggedSlotPositions: [0, 1], rules: strict))
        XCTAssertFalse(try engine.sessionComplete(slotCount: 0, loggedSlotPositions: [], rules: rules))
        XCTAssertFalse(try engine.sessionComplete(slotCount: 3, loggedSlotPositions: [0, 0, 0], rules: rules))
    }

    // MARK: engine-checkin.test.mjs

    private let checkinRules = json(#"{ "checkin": { "reminder_days": 14 } }"#)
    private let checkinBlock = E.Block(id: "bl-1", startsOn: LocalDate("2026-03-01"), createdAt: "2026-02-28T20:00:00Z")
    private func checkinJob(status: String = "done", kind: String = "checkin", created: String = "2026-03-02T08:00:00Z",
                            finished: String? = "2026-03-02T08:10:00Z") -> E.Job {
        E.Job(kind: kind, status: status, createdAt: created, finishedAt: finished)
    }

    func testCheckinDue() throws {
        let due = try engine.checkinDue(jobs: [checkinJob()], activeBlock: checkinBlock, rules: checkinRules, today: TestData.day("2026-03-16"))
        XCTAssertEqual(due, E.CheckinReminder(since: TestData.day("2026-03-02"), days: 14, every: 14))
        XCTAssertNil(try engine.checkinDue(jobs: [checkinJob()], activeBlock: checkinBlock, rules: checkinRules, today: TestData.day("2026-03-15")))

        let fromBlock = try engine.checkinDue(jobs: [], activeBlock: checkinBlock, rules: checkinRules, today: TestData.day("2026-03-20"))
        XCTAssertEqual(fromBlock?.since, TestData.day("2026-03-01"))
        XCTAssertEqual(fromBlock?.days, 19)

        let unstarted = E.Block(id: "bl-1", startsOn: nil, createdAt: "2026-02-28T20:00:00Z")
        XCTAssertEqual(try engine.checkinDue(jobs: [], activeBlock: unstarted, rules: checkinRules, today: TestData.day("2026-03-14"))?.since,
                       TestData.day("2026-02-28"))

        for status in ["queued", "running"] {
            let jobs = [checkinJob(), checkinJob(status: status, created: "2026-03-20T08:00:00Z", finished: nil)]
            XCTAssertNil(try engine.checkinDue(jobs: jobs, activeBlock: checkinBlock, rules: checkinRules, today: TestData.day("2026-03-20")))
        }

        let ask = checkinJob(kind: "ask", created: "2026-03-15T08:00:00Z", finished: "2026-03-15T08:05:00Z")
        XCTAssertNotNil(try engine.checkinDue(jobs: [ask], activeBlock: checkinBlock, rules: checkinRules, today: TestData.day("2026-03-16")))
        XCTAssertNil(try engine.checkinDue(jobs: [], activeBlock: checkinBlock, rules: json("{}"), today: TestData.day("2026-09-01")))
        XCTAssertNil(try engine.checkinDue(jobs: [], activeBlock: nil, rules: checkinRules, today: TestData.day("2026-09-01")))
    }

    // MARK: engine-deload.test.mjs

    private let deloadRules = json("""
    { "stall": { "sessions_to_trigger": 3 },
      "deload": { "triggers": { "stalled_exercises": 2, "effort_above": 8 }, "backstop_weeks": 10, "set_factor": 0.5 } }
    """)

    private func deload(lifts: [E.LiftState] = [], sessions: [E.Session] = [], startsOn: String = "2026-11-01") throws -> E.DeloadStatus {
        try engine.deloadDue(liftState: lifts, sessions: sessions, activeBlock: E.Block(id: "b", startsOn: LocalDate(startsOn)),
                             rules: deloadRules, today: TestData.day("2026-11-13"))
    }

    private func lift(_ name: String, _ stalls: Int, active: Bool = true) -> E.LiftState {
        E.LiftState(exerciseId: name, stallCount: stalls, active: active)
    }

    func testDeloadDue() throws {
        XCTAssertEqual(try deload(), E.DeloadStatus(due: false, reasons: []))

        let stalls = try deload(lifts: [lift("A", 3), lift("B", 4), lift("C", 9, active: false), lift("D", 1)])
        XCTAssertTrue(stalls.due)
        XCTAssertEqual(stalls.reasons.map(\.code), ["stalls"])
        XCTAssertTrue(stalls.reasons[0].text.contains("2 lifts stalled"))
        XCTAssertFalse(try deload(lifts: [lift("A", 3), lift("B", 2)]).due)

        let sessions = [
            E.Session(date: TestData.day("2026-11-10"), kind: "training", status: "done", effort: 9),
            E.Session(date: TestData.day("2026-11-05"), kind: "training", status: "done", effort: 5),
            E.Session(date: TestData.day("2026-11-12"), kind: "training", status: "planned", effort: 10),
        ]
        let effort = try deload(sessions: sessions)
        XCTAssertEqual(effort.reasons.map(\.code), ["effort"])
        XCTAssertTrue(effort.reasons[0].text.contains("9/10 on 2026-11-10"))
        XCTAssertFalse(try deload(sessions: [sessions[1], sessions[2]]).due)
        XCTAssertFalse(try deload(sessions: [E.Session(date: TestData.day("2026-11-10"), kind: "training", status: "partial", effort: 8)]).due)

        XCTAssertFalse(try deload(startsOn: "2026-09-05").due)
        let backstop = try deload(startsOn: "2026-09-04")
        XCTAssertEqual(backstop.reasons.map(\.code), ["backstop"])
        XCTAssertTrue(backstop.reasons[0].text.contains("10 weeks ago"))
    }
}

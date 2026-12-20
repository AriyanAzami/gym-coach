import GymCoachCore
import XCTest
@testable import GymCoach

private typealias E = CoachEngine

private func json(_ text: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

/// The pieces of the web app's screens that the iPhone app now reads from
/// engine.js instead of keeping its own copy.
final class EngineSharedScreenTests: XCTestCase {
    private var engine: CoachEngine!

    override func setUpWithError() throws {
        engine = try CoachEngine()
    }

    // MARK: estimatedOneRepMax

    func testEstimatedOneRepMaxIsTheEnginesEpley() throws {
        XCTAssertEqual(try engine.estimatedOneRepMax(load: 60, reps: 1), 60)
        XCTAssertEqual(try engine.estimatedOneRepMax(load: 60, reps: 6), 72)
        XCTAssertEqual(try engine.estimatedOneRepMax(load: 41.5, reps: 7), 51.2)
        XCTAssertNil(try engine.estimatedOneRepMax(load: 0, reps: 5))
        XCTAssertNil(try engine.estimatedOneRepMax(load: 50, reps: 0))
        XCTAssertEqual(LiftChartBuilder.estimated1RM(weight: 60, reps: 6, engine: engine), 72)
        XCTAssertNil(LiftChartBuilder.estimated1RM(weight: 60, reps: 6, engine: nil))
    }

    func testWeightConverterUsesTheEngine() {
        XCTAssertEqual(WeightConverter.toUnit(100, from: .lb, to: .kg, engine: engine), 45.36)
        XCTAssertEqual(WeightConverter.toUnit(50, from: .kg, to: .kg, engine: nil), 50)
        XCTAssertNil(WeightConverter.toUnit(100, from: .lb, to: .kg, engine: nil))
    }

    // MARK: deloadAsked

    private func job(_ instructions: String?, status: String = "done", created: String) -> E.Job {
        E.Job(kind: "plan", status: status, createdAt: created, finishedAt: nil, instructions: instructions)
    }

    func testDeloadAskedMatchesTheWebMarkerAndWindow() throws {
        let now = TestData.at("2031-06-10T12:00:00Z")
        let recent = job("Deload week: lighter sets please", created: "2031-06-08T09:00:00Z")
        XCTAssertTrue(try engine.deloadAsked(jobs: [recent], now: now))
        XCTAssertFalse(try engine.deloadAsked(jobs: [job("Deload week: x", status: "failed", created: "2031-06-08T09:00:00Z")], now: now))
        XCTAssertFalse(try engine.deloadAsked(jobs: [job("Deload week: x", created: "2031-06-01T09:00:00Z")], now: now))
        XCTAssertFalse(try engine.deloadAsked(jobs: [job("Plan next block", created: "2031-06-09T09:00:00Z")], now: now))
        XCTAssertFalse(try engine.deloadAsked(jobs: [job(nil, created: "2031-06-09T09:00:00Z")], now: now))
        XCTAssertFalse(try engine.deloadAsked(jobs: [], now: now))
    }

    func testTodayHidesTheDeloadPromptOnceOneWasAskedFor() throws {
        let rules = json("""
        { "stall": { "sessions_to_trigger": 3 },
          "deload": { "triggers": { "stalled_exercises": 2, "effort_above": 8 }, "backstop_weeks": 10, "set_factor": 0.5 } }
        """)
        var data = TrainingData()
        data.activeBlock = BlockRecord(id: "blk-1", name: "Block 4", startsOn: TestData.day("2031-06-01"))
        data.liftState = [
            E.LiftState(exerciseId: "ex-a", stallCount: 3, active: true),
            E.LiftState(exerciseId: "ex-b", stallCount: 4, active: true),
        ]
        let today = TestData.day("2031-06-10")
        let now = TestData.at("2031-06-10T12:00:00Z")

        let due = TodayPlanner.deloadReasons(data: data, rules: rules, engine: engine, today: today, now: now)
        XCTAssertEqual(due.map(\.code), ["stalls"])

        // The database returns fractional seconds; the engine must still see the job.
        data.jobs = [JobRecord(kind: "plan", status: "queued", instructions: "Deload week: from Today",
                               createdAt: "2031-06-10T08:15:30.123456+00:00")]
        XCTAssertEqual(TodayPlanner.deloadReasons(data: data, rules: rules, engine: engine, today: today, now: now), [])
    }

    // MARK: newWeighIns parity

    private struct Reading: Decodable, Equatable {
        let date: String
        let weight: Double
        let unit: String
    }

    private struct Disagreement: Decodable, Equatable {
        let date: String
        let stored: Double
        let read: Double
        let unit: String
    }

    private struct Plan: Decodable {
        let add: [Reading]
        let alreadyLogged: [Reading]
        let disagree: [Disagreement]
    }

    func testNewWeighInsMatchesTheEngine() throws {
        let existingJSON = json("""
        [
          { "date": "2031-05-01", "weight": 80.0, "unit": "kg" },
          { "date": "2031-05-02", "weight": 80.0, "unit": "kg" },
          { "date": "2031-05-03", "weight": 176.0, "unit": "lb" },
          { "date": "2031-05-04", "weight": null, "unit": "kg" }
        ]
        """)
        let existing = [
            BodyMetricRow(date: TestData.day("2031-05-01"), weight: 80.0, unit: .kg),
            BodyMetricRow(date: TestData.day("2031-05-02"), weight: 80.0, unit: .kg),
            BodyMetricRow(date: TestData.day("2031-05-03"), weight: 176.0, unit: .lb),
            BodyMetricRow(date: TestData.day("2031-05-04"), weight: nil, unit: .kg),
        ]
        let stamp = TestData.at("2031-05-06T07:00:00Z")
        let read = [
            WeightSample(date: TestData.day("2031-05-01"), value: 80.04, unit: .kg, recordedAt: stamp),
            WeightSample(date: TestData.day("2031-05-02"), value: 80.2, unit: .kg, recordedAt: stamp),
            WeightSample(date: TestData.day("2031-05-03"), value: 80.0, unit: .kg, recordedAt: stamp),
            WeightSample(date: TestData.day("2031-05-04"), value: 79.5, unit: .kg, recordedAt: stamp),
            WeightSample(date: TestData.day("2031-05-05"), value: 79.9, unit: .kg, recordedAt: stamp),
        ]
        let readJSON = json("[" + read.map {
            #"{ "date": "\#($0.date.description)", "weight": \#($0.value), "unit": "\#($0.unit.rawValue)" }"#
        }.joined(separator: ",") + "]")

        let fromEngine: Plan = try engine.call("newWeighIns", readJSON, existingJSON)
        let fromSwift = WeighIns.newWeighIns(read: read, existing: existing)

        func readings(_ samples: [WeightSample]) -> [Reading] {
            samples.map { Reading(date: $0.date.description, weight: $0.value, unit: $0.unit.rawValue) }
        }
        XCTAssertEqual(readings(fromSwift.add), fromEngine.add)
        XCTAssertEqual(readings(fromSwift.alreadyLogged), fromEngine.alreadyLogged)
        XCTAssertEqual(
            fromSwift.disagree.map { Disagreement(date: $0.date.description, stored: $0.stored, read: $0.read, unit: $0.unit.rawValue) },
            fromEngine.disagree
        )
        XCTAssertEqual(fromEngine.add.map(\.date), ["2031-05-05"])
        XCTAssertEqual(fromEngine.disagree.map(\.date), ["2031-05-02", "2031-05-04"])
    }
}

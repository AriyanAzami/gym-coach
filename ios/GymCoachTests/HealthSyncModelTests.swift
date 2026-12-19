import GymCoachCore
import XCTest
@testable import GymCoach

private struct FakeHealthSource: HealthSource {
    var isAvailable = true
    var unit: WeightUnit = .kg
    var readings: [BodyMassReading] = []
    var workout: StrengthWorkout?

    func requestAuthorization() async throws {}
    func preferredWeightUnit() async throws -> WeightUnit { unit }

    func bodyMass(from start: Date, to end: Date) async throws -> [BodyMassReading] {
        readings.filter { $0.recordedAt >= start && $0.recordedAt <= end }
    }

    func latestStrengthWorkout(since: Date) async throws -> StrengthWorkout? {
        workout.flatMap { $0.end >= since ? $0 : nil }
    }
}

private let now = TestData.at("2026-03-02T21:00:00Z")
private let appURL = URL(string: "https://example.test/app/")!

private func reading(_ iso: String, _ kilograms: Double) -> BodyMassReading {
    BodyMassReading(recordedAt: TestData.at(iso), kilograms: kilograms)
}

private func workout(endingAt end: Date, basal: Double? = 80, heartRates: [Double] = [110, 130, 150, 126]) -> StrengthWorkout {
    let start = end.addingTimeInterval(-3300)
    return StrengthWorkout(
        start: start,
        end: end,
        duration: 3000,
        activeKilocalories: 320,
        basalKilocalories: basal,
        heartRates: heartRates.enumerated().map { HeartRateReading(date: start.addingTimeInterval(Double($0.offset) * 60), bpm: $0.element) },
        effortScore: 7
    )
}

final class HealthSyncModelTests: XCTestCase {
    @MainActor
    private func makeModel(
        source: FakeHealthSource,
        transport: RecordingTransport = RecordingTransport(),
        opened: Box<[URL]> = Box([])
    ) -> HealthSyncModel {
        HealthSyncModel(
            source: source,
            tokenProvider: { TestData.token() },
            makeREST: { SupabaseREST(config: TestData.config, accessToken: $0, transport: transport) },
            webAppURL: appURL,
            openInWebView: { opened.value.append($0) },
            now: { now },
            timeZone: TestData.utc
        )
    }

    func testWeightSamplesUseThePreferredUnit() throws {
        let readings = [reading("2026-03-02T07:00:00Z", 80)]

        let pounds = HealthSyncModel.weightSamples(readings, unit: .lb, timeZone: TestData.utc)
        XCTAssertEqual(try XCTUnwrap(pounds.first).value, 176.37, accuracy: 0.000_1)
        XCTAssertEqual(pounds.first?.unit, .lb)
        XCTAssertEqual(pounds.first?.date, TestData.day("2026-03-02"))

        let kilograms = HealthSyncModel.weightSamples(readings, unit: .kg, timeZone: TestData.utc)
        XCTAssertEqual(try XCTUnwrap(kilograms.first).value, 80, accuracy: 0.000_1)
        XCTAssertEqual(kilograms.first?.unit, .kg)

        let fromPoundScale = Measurement(value: 165.4, unit: UnitMass.pounds).converted(to: .kilograms).value
        let roundTrip = HealthSyncModel.weightSamples([reading("2026-03-02T07:00:00Z", fromPoundScale)], unit: .lb, timeZone: TestData.utc)
        XCTAssertEqual(roundTrip.first?.value, 165.4)
    }

    @MainActor
    func testOnlyNewWeighInsAreInsertedAndDisagreementsAreLeftAlone() async throws {
        let existing = #"[{"id":"b1","date":"2026-02-28","weight":82.0,"unit":"kg","notes":null},{"id":"b2","date":"2026-03-01","weight":80.0,"unit":"kg","notes":null}]"#
        let inserted = #"[{"id":"b3","date":"2026-03-02","weight":79.8,"unit":"kg","notes":null}]"#
        let transport = RecordingTransport([TestData.json(existing), TestData.json(inserted, status: 201)])
        let source = FakeHealthSource(unit: .kg, readings: [
            reading("2026-02-20T07:00:00Z", 85.0),
            reading("2026-02-28T07:00:00Z", 81.0),
            reading("2026-03-01T07:00:00Z", 80.0),
            reading("2026-03-02T07:00:00Z", 79.6),
            reading("2026-03-02T20:00:00Z", 79.8),
        ])
        let model = makeModel(source: source, transport: transport)
        model.days = 7

        await model.checkWeighIns()
        XCTAssertNil(model.message)
        let plan = try XCTUnwrap(model.plan)
        XCTAssertEqual(plan.add.map(\.date), [TestData.day("2026-03-02")])
        XCTAssertEqual(plan.add.map(\.value), [79.8])
        XCTAssertEqual(plan.alreadyLogged.map(\.date), [TestData.day("2026-02-28"), TestData.day("2026-03-01")])
        XCTAssertEqual(plan.disagree.map(\.date), [TestData.day("2026-02-28")])
        XCTAssertEqual(plan.disagree.first?.stored, 82)
        XCTAssertEqual(plan.disagree.first?.read, 81)

        await model.saveNewWeighIns()
        XCTAssertEqual(model.message, "Saved 1 weigh-in.")
        XCTAssertNil(model.plan)

        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.method), ["GET", "POST"])
        XCTAssertEqual(TestData.query(requests[0]), [
            "select=id,date,weight,unit,notes",
            "date=gte.2026-02-24",
            "date=lte.2026-03-02",
            "order=date.asc",
        ])
        let rows = try TestData.bodyRows(requests[1])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["date"] as? String, "2026-03-02")
        XCTAssertEqual(try XCTUnwrap(rows.first?["weight"] as? Double), 79.8, accuracy: 0.000_1)
        XCTAssertEqual(rows.first?["unit"] as? String, "kg")
    }

    @MainActor
    func testWeighInsAreSentInPoundsWhenHealthPrefersPounds() async throws {
        let transport = RecordingTransport([TestData.json("[]"), TestData.json("[]", status: 201)])
        let model = makeModel(source: FakeHealthSource(unit: .lb, readings: [reading("2026-03-02T07:00:00Z", 80)]), transport: transport)

        await model.checkWeighIns()
        XCTAssertEqual(model.unit, .lb)
        await model.saveNewWeighIns()

        let requests = await transport.requests
        let rows = try TestData.bodyRows(requests[1])
        XCTAssertEqual(rows.first?["unit"] as? String, "lb")
        XCTAssertEqual(try XCTUnwrap(rows.first?["weight"] as? Double), 176.37, accuracy: 0.000_1)
    }

    @MainActor
    func testNothingIsInsertedWhenEveryDateIsLogged() async throws {
        let existing = #"[{"id":"b1","date":"2026-03-02","weight":79.0,"unit":"kg","notes":null}]"#
        let transport = RecordingTransport([TestData.json(existing)])
        let model = makeModel(source: FakeHealthSource(readings: [reading("2026-03-02T07:00:00Z", 79.8)]), transport: transport)

        await model.checkWeighIns()
        XCTAssertEqual(model.plan?.add.count, 0)
        XCTAssertEqual(model.plan?.disagree.count, 1)
        await model.saveNewWeighIns()

        let methods = await transport.requests.map(\.method)
        XCTAssertEqual(methods, ["GET"])
    }

    func testWorkoutSummaryFromSamples() {
        let summary = workout(endingAt: now).summary
        XCTAssertEqual(summary.durationMin, 50)
        XCTAssertEqual(summary.activeCalories, 320)
        XCTAssertEqual(summary.totalCalories, 400)
        XCTAssertEqual(summary.avgHR, 129)
        XCTAssertEqual(summary.peakHR, 150)
        XCTAssertEqual(summary.effort1to10, 7)
        XCTAssertEqual(summary.zoneMinutes, [:])

        let sparse = workout(endingAt: now, basal: nil, heartRates: []).summary
        XCTAssertNil(sparse.totalCalories)
        XCTAssertNil(sparse.avgHR)
        XCTAssertNil(sparse.peakHR)
    }

    @MainActor
    func testPrefillURLIsHandedToTheWebView() async throws {
        let opened = Box<[URL]>([])
        let model = makeModel(source: FakeHealthSource(workout: workout(endingAt: TestData.at("2026-03-02T18:00:00Z"))), opened: opened)

        await model.findLatestWorkout()
        XCTAssertNotNil(model.workout)
        model.sendToFinishSession()

        XCTAssertEqual(opened.value.count, 1)
        let url = try XCTUnwrap(opened.value.first)
        XCTAssertEqual(url.host(), "example.test")
        XCTAssertEqual(url.path(), "/app/")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query, [
            "duration_min": "50",
            "calories": "320",
            "avg_hr": "129",
            "peak_hr": "150",
            "effort_1_10": "7",
            "watch": "Total Calories 400",
        ])
    }

    @MainActor
    func testWorkoutOlderThanADayIsNotOffered() async {
        let opened = Box<[URL]>([])
        let model = makeModel(source: FakeHealthSource(workout: workout(endingAt: TestData.at("2026-03-01T08:00:00Z"))), opened: opened)

        await model.findLatestWorkout()
        XCTAssertNil(model.workout)
        XCTAssertTrue(model.hasSearchedWorkout)
        model.sendToFinishSession()
        XCTAssertEqual(opened.value, [])
    }
}

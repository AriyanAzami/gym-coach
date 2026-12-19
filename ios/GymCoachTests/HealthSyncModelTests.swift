import GymCoachCore
import XCTest
@testable import GymCoach

private struct FakeHealthSource: HealthSource {
    var isAvailable = true
    var unit: WeightUnit = .kg
    var readings: [BodyMassReading] = []
    var workout: StrengthWorkout?
    let authorizations = Recorder<Bool>()
    let workoutSearches = Recorder<Date>()

    func requestAuthorization() async throws {
        await authorizations.record(true)
    }

    func preferredWeightUnit() async throws -> WeightUnit { unit }

    func bodyMass(from start: Date, to end: Date) async throws -> [BodyMassReading] {
        readings.filter { $0.recordedAt >= start && $0.recordedAt <= end }
    }

    func latestStrengthWorkout(since: Date) async throws -> StrengthWorkout? {
        await workoutSearches.record(since)
        return workout.flatMap { $0.end >= since ? $0 : nil }
    }
}

private let now = TestData.at("2026-03-02T21:00:00Z")
private let appURL = URL(string: "https://example.test/app/")!
private let newYork = TimeZone(identifier: "America/New_York")!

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
        opened: Box<[URL]> = Box([]),
        reloads: Box<Int> = Box(0),
        tokenProvider: @escaping @MainActor () async throws -> SessionToken = { TestData.token() },
        timeZone: TimeZone = TestData.utc
    ) -> HealthSyncModel {
        HealthSyncModel(
            source: source,
            tokenProvider: tokenProvider,
            makeREST: { SupabaseREST(config: TestData.config, accessToken: $0, transport: transport) },
            webAppURL: appURL,
            openInWebView: { opened.value.append($0) },
            reloadWebApp: { reloads.value += 1 },
            now: { now },
            timeZone: timeZone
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
        let transport = RecordingTransport([TestData.json(existing), TestData.json(existing), TestData.json(inserted, status: 201)])
        let source = FakeHealthSource(unit: .kg, readings: [
            reading("2026-02-20T07:00:00Z", 85.0),
            reading("2026-02-28T07:00:00Z", 81.0),
            reading("2026-03-01T07:00:00Z", 80.0),
            reading("2026-03-02T07:00:00Z", 79.6),
            reading("2026-03-02T20:00:00Z", 79.8),
        ])
        let reloads = Box(0)
        let model = makeModel(source: source, transport: transport, reloads: reloads)
        model.days = 7

        await model.checkWeighIns()
        XCTAssertNil(model.message)
        XCTAssertNil(model.errorMessage)
        let plan = try XCTUnwrap(model.plan)
        XCTAssertEqual(plan.add.map(\.date), [TestData.day("2026-03-02")])
        XCTAssertEqual(plan.add.map(\.value), [79.8])
        XCTAssertEqual(plan.alreadyLogged.map(\.date), [TestData.day("2026-02-28"), TestData.day("2026-03-01")])
        XCTAssertEqual(plan.disagree.map(\.date), [TestData.day("2026-02-28")])
        XCTAssertEqual(plan.disagree.first?.stored, 82)
        XCTAssertEqual(plan.disagree.first?.read, 81)
        XCTAssertEqual(plan.differentUnit, [])

        await model.saveNewWeighIns()
        XCTAssertEqual(model.message, "Saved 1 weigh-in.")
        XCTAssertNil(model.plan)
        XCTAssertEqual(reloads.value, 1)

        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.method), ["GET", "GET", "POST"])
        let range = [
            "select=id,date,weight,unit,notes",
            "date=gte.2026-02-24",
            "date=lte.2026-03-02",
            "order=date.asc",
        ]
        XCTAssertEqual(TestData.query(requests[0]), range)
        XCTAssertEqual(TestData.query(requests[1]), range)
        let rows = try TestData.bodyRows(requests[2])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["date"] as? String, "2026-03-02")
        XCTAssertEqual(try XCTUnwrap(rows.first?["weight"] as? Double), 79.8, accuracy: 0.000_1)
        XCTAssertEqual(rows.first?["unit"] as? String, "kg")
    }

    @MainActor
    func testSaveSkipsADateLoggedBetweenCheckAndSave() async throws {
        let loggedMeanwhile = #"[{"id":"b9","date":"2026-03-01","weight":80.4,"unit":"kg","notes":null}]"#
        let inserted = #"[{"id":"b10","date":"2026-03-02","weight":80.1,"unit":"kg","notes":null}]"#
        let transport = RecordingTransport([TestData.json("[]"), TestData.json(loggedMeanwhile), TestData.json(inserted, status: 201)])
        let reloads = Box(0)
        let model = makeModel(
            source: FakeHealthSource(readings: [reading("2026-03-01T07:00:00Z", 80.4), reading("2026-03-02T07:00:00Z", 80.1)]),
            transport: transport,
            reloads: reloads
        )
        model.days = 7

        await model.checkWeighIns()
        XCTAssertEqual(model.plan?.add.map(\.date), [TestData.day("2026-03-01"), TestData.day("2026-03-02")])

        await model.saveNewWeighIns()
        XCTAssertEqual(model.message, "Saved 1 weigh-in. 1 skipped because it was logged meanwhile.")
        XCTAssertNil(model.plan)
        XCTAssertEqual(reloads.value, 1)

        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.method), ["GET", "GET", "POST"])
        XCTAssertEqual(try TestData.bodyRows(requests[2]).map { $0["date"] as? String }, ["2026-03-02"])

        await model.saveNewWeighIns()
        let afterSecondTap = await transport.requests.count
        XCTAssertEqual(afterSecondTap, 3)
    }

    @MainActor
    func testWeighInsAreSentInPoundsWhenHealthPrefersPounds() async throws {
        let transport = RecordingTransport([TestData.json("[]"), TestData.json("[]"), TestData.json("[]", status: 201)])
        let model = makeModel(source: FakeHealthSource(unit: .lb, readings: [reading("2026-03-02T07:00:00Z", 80)]), transport: transport)

        await model.checkWeighIns()
        XCTAssertEqual(model.unit, .lb)
        await model.saveNewWeighIns()

        let requests = await transport.requests
        let rows = try TestData.bodyRows(requests[2])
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

    @MainActor
    func testADateLoggedInAnotherUnitIsGroupedApartAndNeverWritten() async throws {
        let existing = #"[{"id":"b1","date":"2026-02-28","weight":80.0,"unit":"kg","notes":null},{"id":"b2","date":"2026-03-01","weight":177.2,"unit":"lb","notes":null}]"#
        let transport = RecordingTransport([TestData.json(existing), TestData.json(existing), TestData.json("[]", status: 201)])
        let model = makeModel(
            source: FakeHealthSource(unit: .kg, readings: [
                reading("2026-02-28T07:00:00Z", 80.0),
                reading("2026-03-01T07:00:00Z", 80.3),
                reading("2026-03-02T07:00:00Z", 80.1),
            ]),
            transport: transport
        )
        model.days = 7

        await model.checkWeighIns()
        let plan = try XCTUnwrap(model.plan)
        XCTAssertEqual(plan.add.map(\.date), [TestData.day("2026-03-02")])
        XCTAssertEqual(plan.alreadyLogged.map(\.date), [TestData.day("2026-02-28")])
        XCTAssertEqual(plan.disagree, [])
        XCTAssertEqual(plan.differentUnit, [
            UnitMismatch(date: TestData.day("2026-03-01"), stored: 177.2, storedUnit: .lb, read: 80.3, readUnit: .kg),
        ])

        await model.saveNewWeighIns()
        let requests = await transport.requests
        XCTAssertEqual(try TestData.bodyRows(requests[2]).map { $0["date"] as? String }, ["2026-03-02"])
    }

    func testAStoredRowWithNoUnitCountsAsLogged() {
        let day = TestData.day("2026-03-01")
        let review = WeighInReview(
            range: day...day,
            read: [WeightSample(date: day, value: 80.3, unit: .kg, recordedAt: TestData.at("2026-03-01T07:00:00Z"))],
            existing: [BodyMetricRow(date: day, weight: nil, unit: nil)]
        )
        XCTAssertEqual(review.alreadyLogged.map(\.date), [day])
        XCTAssertEqual(review.differentUnit, [])
    }

    @MainActor
    func testHealthAccessIsRequestedOnceBeforeTheFirstRead() async {
        let source = FakeHealthSource(readings: [reading("2026-03-02T07:00:00Z", 80)])
        let model = makeModel(source: source, transport: RecordingTransport([TestData.json("[]"), TestData.json("[]")]))

        await model.checkWeighIns()
        await model.findLatestWorkout()
        await model.checkWeighIns()

        let requests = await source.authorizations.values
        XCTAssertEqual(requests.count, 1)
    }

    @MainActor
    func testNoWeighInsSaysHealthAccessMayBeOff() async {
        let model = makeModel(source: FakeHealthSource(), transport: RecordingTransport([TestData.json("[]")]))

        await model.checkWeighIns()
        XCTAssertTrue(model.mayLackHealthAccess)
        XCTAssertEqual(model.message?.contains("Health access for Gym Coach may be off"), true)
        XCTAssertNil(model.errorMessage)
    }

    @MainActor
    func testExpiredSessionOffersAReloadTheOwnerTaps() async {
        let reloads = Box(0)
        let transport = RecordingTransport()
        let model = makeModel(
            source: FakeHealthSource(readings: [reading("2026-03-02T07:00:00Z", 80)]),
            transport: transport,
            reloads: reloads,
            tokenProvider: { throw SessionBridgeError.sessionExpired }
        )

        await model.checkWeighIns()
        XCTAssertEqual(model.errorMessage, SessionBridgeError.sessionExpired.localizedDescription)
        XCTAssertTrue(model.offersWebReload)
        XCTAssertEqual(reloads.value, 0)

        model.reloadWebApp()
        XCTAssertEqual(reloads.value, 1)
        XCTAssertFalse(model.offersWebReload)
        let count = await transport.requests.count
        XCTAssertEqual(count, 0)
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
        XCTAssertTrue(model.sendToFinishSession())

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
    func testWorkoutSearchStartsAtLocalMidnightYesterday() async {
        let source = FakeHealthSource()
        let model = makeModel(source: source, timeZone: newYork)

        XCTAssertEqual(model.workoutSearchStart, TestData.at("2026-03-01T05:00:00Z"))
        await model.findLatestWorkout()
        let searches = await source.workoutSearches.values
        XCTAssertEqual(searches, [TestData.at("2026-03-01T05:00:00Z")])
    }

    @MainActor
    func testWorkoutYesterdayMorningIsOfferedThoughOlderThanADay() async {
        let model = makeModel(source: FakeHealthSource(workout: workout(endingAt: TestData.at("2026-03-01T08:00:00Z"))))

        await model.findLatestWorkout()
        XCTAssertEqual(model.workout?.end, TestData.at("2026-03-01T08:00:00Z"))
    }

    @MainActor
    func testWorkoutBeforeYesterdayIsNotOffered() async {
        let opened = Box<[URL]>([])
        let model = makeModel(source: FakeHealthSource(workout: workout(endingAt: TestData.at("2026-02-28T22:00:00Z"))), opened: opened)

        await model.findLatestWorkout()
        XCTAssertNil(model.workout)
        XCTAssertTrue(model.hasSearchedWorkout)
        XCTAssertTrue(model.mayLackHealthAccess)
        XCTAssertFalse(model.sendToFinishSession())
        XCTAssertEqual(opened.value, [])
    }
}

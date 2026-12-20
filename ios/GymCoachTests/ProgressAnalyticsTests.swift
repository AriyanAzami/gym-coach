import GymCoachCore
import XCTest
@testable import GymCoach

private typealias F = TrainingFixture

private struct FakeHistoryHealthSource: HealthSource {
    var isAvailable = true
    var historyWorkouts: [HealthWorkout] = []
    var hrByStart: [Date: [HeartRateReading]] = [:]

    func requestAuthorization() async throws {}
    func preferredWeightUnit() async throws -> WeightUnit { .kg }
    func bodyMass(from start: Date, to end: Date) async throws -> [BodyMassReading] { [] }
    func latestStrengthWorkout(since: Date) async throws -> StrengthWorkout? { nil }

    func workouts(from start: Date, to end: Date) async throws -> [HealthWorkout] {
        historyWorkouts.filter { $0.end >= start && $0.start <= end }
    }

    func heartRates(from start: Date, to end: Date) async throws -> [HeartRateReading] {
        hrByStart[start] ?? []
    }
}

final class ProgressAnalyticsTests: XCTestCase {

    // MARK: - Lift chart data shaping

    func testLiftExposuresCollapseSetsPerSessionAndComputeEpley1RM() throws {
        let engine = try CoachEngine()
        let rows = [
            LiftHistoryRow(sessionID: "s1", date: TestData.day("2026-01-10"), exerciseID: "ex-1", setNo: 1, weight: 80, unit: .kg, reps: 8),
            LiftHistoryRow(sessionID: "s1", date: TestData.day("2026-01-10"), exerciseID: "ex-1", setNo: 2, weight: 85, unit: .kg, reps: 6),
            LiftHistoryRow(sessionID: "s1", date: TestData.day("2026-01-10"), exerciseID: "ex-1", setNo: 3, weight: 90, unit: .kg, reps: 10, partial: true),
            LiftHistoryRow(sessionID: "s2", date: TestData.day("2026-01-24"), exerciseID: "ex-1", setNo: 1, weight: 90, unit: .kg, reps: 1),
        ]

        let exposures = LiftChartBuilder.exposures(from: rows, engine: engine)
        XCTAssertEqual(exposures.count, 2)

        // Session 1: top weight is 90, but full-set e1RM ignores the partial set (85 * (1 + 6/30) = 102.0 vs 80 * (1 + 8/30) = 101.3).
        XCTAssertEqual(exposures[0].sessionID, "s1")
        XCTAssertEqual(exposures[0].topWeight, 90)
        XCTAssertEqual(exposures[0].estimated1RM, 102.0)
        XCTAssertEqual(exposures[0].reps, [8, 6, 10])

        // Session 2: single at 90 kg -> e1RM is 90.0.
        XCTAssertEqual(exposures[1].sessionID, "s2")
        XCTAssertEqual(exposures[1].topWeight, 90)
        XCTAssertEqual(exposures[1].estimated1RM, 90.0)
    }

    func testLiftSummaryFiltersByRangeAndComputesDeltas() throws {
        let engine = try CoachEngine()
        let today = TestData.day("2026-04-01")
        let rows = [
            LiftHistoryRow(sessionID: "old", date: TestData.day("2025-11-01"), exerciseID: "ex-1", setNo: 1, weight: 100, unit: .lb, reps: 8),
            LiftHistoryRow(sessionID: "mid", date: TestData.day("2026-02-20"), exerciseID: "ex-1", setNo: 1, weight: 110, unit: .lb, reps: 8),
            LiftHistoryRow(sessionID: "new", date: TestData.day("2026-03-28"), exerciseID: "ex-1", setNo: 1, weight: 120, unit: .lb, reps: 8),
        ]

        let all = LiftChartBuilder.summarize(rows: rows, range: .all, today: today, engine: engine)
        XCTAssertEqual(all.exposures.count, 3)
        XCTAssertEqual(all.bestWeight, 120)
        XCTAssertEqual(all.weightDelta, 20)
        XCTAssertEqual(all.unit, .lb)

        let recent = LiftChartBuilder.summarize(rows: rows, range: .weeks8, today: today, engine: engine)
        XCTAssertEqual(recent.exposures.map(\.sessionID), ["mid", "new"])
        XCTAssertEqual(recent.weightDelta, 10)
    }

    func testLiftExposuresNormalizeMixedUnitsToLatestUnit() throws {
        let engine = try CoachEngine()
        let rows = [
            LiftHistoryRow(sessionID: "s1", date: TestData.day("2026-02-01"), exerciseID: "ex-1", setNo: 1, weight: 100, unit: .lb, reps: 5),
            LiftHistoryRow(sessionID: "s2", date: TestData.day("2026-02-08"), exerciseID: "ex-1", setNo: 1, weight: 50, unit: .kg, reps: 5),
        ]
        let exposures = LiftChartBuilder.exposures(from: rows, engine: engine)
        XCTAssertEqual(exposures.map(\.unit), [.kg, .kg])
        XCTAssertEqual(exposures[0].topWeight, 45.36, accuracy: 0.001)
        XCTAssertEqual(exposures[1].topWeight, 50)
    }

    // MARK: - Weekly hard sets per muscle vs rules targets

    func testWeeklyVolumeUsesRulesTargetsAndPriorityOrder() throws {
        let engine = try CoachEngine()
        let rules = F.json("""
        {
          "volume": {
            "min_weekly_sets": { "default": 8, "by_muscle": { "chest": 12 } }
          },
          "priority": ["back", "chest", "shoulders"]
        }
        """)
        let thisWeek = TestData.day("2026-03-02")
        let lastWeek = TestData.day("2026-02-23")
        let rows = [
            WeeklyVolumeRow(weekStart: lastWeek, muscle: "chest", totalSets: 20, directSets: 20),
            WeeklyVolumeRow(weekStart: thisWeek, muscle: "chest", totalSets: 9, directSets: 6, indirectSets: 3),
            WeeklyVolumeRow(weekStart: thisWeek, muscle: "back", totalSets: 10, directSets: 10, indirectSets: 0),
        ]

        let items = VolumeSummaryBuilder.build(weeklyVolume: rows, rules: rules, engine: engine, today: TestData.day("2026-03-04"))
        XCTAssertEqual(items.map(\.muscle), ["back", "chest", "shoulders"])
        XCTAssertEqual(items[0].totalSets, 10)
        XCTAssertEqual(items[0].target, 8)
        XCTAssertTrue(items[0].isMet)

        XCTAssertEqual(items[1].totalSets, 9)
        XCTAssertEqual(items[1].directSets, 6)
        XCTAssertEqual(items[1].target, 12)
        XCTAssertEqual(items[1].shortBy, 3)
        XCTAssertFalse(items[1].isMet)

        XCTAssertEqual(items[2].totalSets, 0)
        XCTAssertEqual(items[2].target, 8)
        XCTAssertEqual(items[2].shortBy, 8)
    }

    // MARK: - Body weight trend & smoothing parity with web

    func testWeightPointsMatchesWebDedupAndUnitConversion() throws {
        let engine = try CoachEngine()
        let metrics = [
            BodyMetricRow(date: TestData.day("2026-11-04"), weight: 92.2, unit: .kg),
            BodyMetricRow(date: TestData.day("2026-11-12"), weight: 100, unit: .lb),
            BodyMetricRow(date: TestData.day("2026-11-12"), weight: 50, unit: .kg),
            BodyMetricRow(date: TestData.day("2026-11-13"), weight: nil, unit: nil),
        ]
        let points = BodyTrendBuilder.weightPoints(bodyMetrics: metrics, bodyTrend: [], unit: .kg, engine: engine)
        XCTAssertEqual(points.map(\.date), [TestData.day("2026-11-04"), TestData.day("2026-11-12")])
        XCTAssertEqual(points[0].value, 92.2, accuracy: 0.001)
        XCTAssertEqual(points[1].value, 45.36, accuracy: 0.001)
    }

    func testWeightPointsFallsBackToBodyTrendWhenBodyMetricsEmpty() throws {
        let engine = try CoachEngine()
        let trend = [
            BodyTrendRow(weekStart: TestData.day("2026-11-02"), avgWeight: 70.4, unit: .kg, entries: 3, rate3w: 0.13),
            BodyTrendRow(weekStart: TestData.day("2026-10-12"), avgWeight: 70.0, unit: .kg, entries: 2, rate3w: nil),
        ]
        let points = BodyTrendBuilder.weightPoints(bodyMetrics: [], bodyTrend: trend, unit: .kg, engine: engine)
        XCTAssertEqual(points.map(\.date), [TestData.day("2026-10-12"), TestData.day("2026-11-02")])
        XCTAssertEqual(points.map(\.value), [70.0, 70.4])
    }

    func testLinearTrendAndAverageMatchWebChartsJs() throws {
        // Same fabricated dates and values as test/charts.test.mjs.
        let points = [
            BodyWeightPoint(date: TestData.day("2026-10-01"), value: 80.0),
            BodyWeightPoint(date: TestData.day("2026-10-03"), value: 80.4),
            BodyWeightPoint(date: TestData.day("2026-11-01"), value: 81.2),
        ]
        let avg = try XCTUnwrap(BodyTrendBuilder.average(points: points))
        XCTAssertEqual(avg, 80.5333, accuracy: 0.001)

        let trend = try XCTUnwrap(BodyTrendBuilder.linearTrend(points: points))
        XCTAssertEqual(trend.startDate, TestData.day("2026-10-01"))
        XCTAssertEqual(trend.endDate, TestData.day("2026-11-01"))
        // Expected OLS over x = [0, 2, 31], y = [80.0, 80.4, 81.2]:
        // mx = 11, my = 80.533333..., sxx = 121 + 81 + 400 = 602, sxy = 20.4, slope = 0.033887043...
        XCTAssertEqual(trend.startValue, 80.1606, accuracy: 0.001)
        XCTAssertEqual(trend.endValue, 81.2111, accuracy: 0.001)
        XCTAssertEqual(trend.slopePerWeek, 0.2372, accuracy: 0.001)

        // Single reading produces no trend line and no NaN.
        XCTAssertNil(BodyTrendBuilder.linearTrend(points: [points[0]]))
    }

    func testRolling7DaySmoothingTracksWindowAndHandlesGaps() {
        let points = [
            BodyWeightPoint(date: TestData.day("2026-03-01"), value: 70.0),
            BodyWeightPoint(date: TestData.day("2026-03-03"), value: 72.0),
            BodyWeightPoint(date: TestData.day("2026-03-05"), value: 71.0),
            BodyWeightPoint(date: TestData.day("2026-03-10"), value: 74.0),
        ]
        let smoothed = BodyTrendBuilder.smoothed(points: points, windowDays: 7)
        XCTAssertEqual(smoothed[0].smoothed, 70.0)
        XCTAssertEqual(smoothed[1].smoothed, 71.0)
        XCTAssertEqual(smoothed[2].smoothed, 71.0)
        // On 2026-03-10, 7-day window is [2026-03-04, 2026-03-10] -> {71.0, 74.0} -> 72.5.
        XCTAssertEqual(smoothed[3].smoothed, 72.5)
    }

    func testEngineBodyStatusParity() throws {
        let engine = try CoachEngine()
        let rules = F.json("""
        { "nutrition": { "protein_g_per_kg": 2, "gain_band_kg_per_week": [0.1, 0.3] } }
        """)
        let trend = [
            BodyTrendRow(weekStart: TestData.day("2026-01-05"), avgWeight: 70, unit: .kg, entries: 3, rate3w: nil),
            BodyTrendRow(weekStart: TestData.day("2026-01-26"), avgWeight: 70.5, unit: .kg, entries: 3, rate3w: 0.02),
        ]
        let status = try XCTUnwrap(try engine.bodyStatus(bodyTrend: trend, rules: rules))
        XCTAssertEqual(status.latestKg, 70.5)
        XCTAssertEqual(status.rateKgPerWeek, 0.02)
        XCTAssertEqual(status.verdict, "below_band")
        XCTAssertEqual(status.proteinGPerDay, 141)

        XCTAssertNil(try engine.bodyStatus(bodyTrend: [], rules: rules))
    }

    // MARK: - Apple Watch workout list mapping

    func testWorkoutListMappingSortsNewestFirstAndLinksBestSameDaySession() {
        let older = HealthWorkout(
            id: UUID(),
            activityName: "Running",
            symbolName: "figure.run",
            isStrength: false,
            start: TestData.at("2026-03-01T08:00:00Z"),
            end: TestData.at("2026-03-01T08:35:00Z"),
            duration: 2100,
            activeKilocalories: 310,
            basalKilocalories: 45,
            avgHeartRate: 148,
            maxHeartRate: 169,
            sourceDevice: "Apple Watch"
        )
        let newer = HealthWorkout(
            id: UUID(),
            activityName: "Traditional Strength",
            symbolName: "figure.strengthtraining.traditional",
            isStrength: true,
            start: TestData.at("2026-03-02T17:15:00Z"),
            end: TestData.at("2026-03-02T18:05:00Z"),
            duration: 3000,
            activeKilocalories: 340,
            basalKilocalories: 70,
            avgHeartRate: 126,
            maxHeartRate: 158,
            sourceDevice: "Apple Watch"
        )
        let sessions = [
            SessionRecord(id: "s-planned", date: TestData.day("2026-03-02"), blockID: "b1", dayIndex: 0, status: "planned", createdAt: "2026-03-02T17:10:00Z"),
            SessionRecord(id: "s-done", date: TestData.day("2026-03-02"), blockID: "b1", dayIndex: 0, status: "done", createdAt: "2026-03-02T17:12:00Z"),
            SessionRecord(id: "s-skipped", date: TestData.day("2026-03-01"), blockID: "b1", dayIndex: 1, status: "skipped"),
        ]
        let days = [CoachEngine.Day(id: "day-a", dayIndex: 0, name: "Upper A")]

        let mapped = WorkoutHistoryMapper.map(workouts: [older, newer], sessions: sessions, days: days, timeZone: TestData.utc)
        XCTAssertEqual(mapped.map(\.workout.id), [newer.id, older.id])
        XCTAssertEqual(mapped[0].matchingSession?.id, "s-done")
        XCTAssertEqual(mapped[0].matchingSessionTitle, "Upper A")
        XCTAssertNil(mapped[1].matchingSession)

        let statsFromWorkout = WorkoutHistoryMapper.heartRateStats(workout: newer, samples: [])
        XCTAssertEqual(statsFromWorkout.avg, 126)
        XCTAssertEqual(statsFromWorkout.max, 158)

        let samples = [
            HeartRateReading(date: TestData.at("2026-03-02T17:20:00Z"), bpm: 110),
            HeartRateReading(date: TestData.at("2026-03-02T17:40:00Z"), bpm: 150),
        ]
        let statsFromSamples = WorkoutHistoryMapper.heartRateStats(workout: newer, samples: samples)
        XCTAssertEqual(statsFromSamples.avg, 130)
        XCTAssertEqual(statsFromSamples.max, 150)
        XCTAssertEqual(statsFromSamples.min, 110)
    }

    // MARK: - Empty data safety & ProgressModel

    @MainActor
    func testNoCrashOnCompletelyEmptyData() async {
        let backend = FakeTrainingBackend(data: TrainingData())
        let store = makeTrainingStore(backend)
        await store.load()
        let model = ProgressModel(store: store, health: FakeHistoryHealthSource(isAvailable: false))

        await model.appear()
        XCTAssertTrue(model.loggedLifts.isEmpty)
        XCTAssertEqual(model.liftSummary, .empty)
        XCTAssertTrue(model.volumeItems.isEmpty)
        XCTAssertFalse(model.bodyData.hasAnyData)
        XCTAssertTrue(model.bodyData.points.isEmpty)
        XCTAssertNil(model.bodyData.linearTrend)
        XCTAssertNil(model.bodyData.average)
        XCTAssertTrue(model.filteredHistoryItems.isEmpty)

        XCTAssertTrue(LiftChartBuilder.exposures(from: [], engine: nil).isEmpty)
        XCTAssertEqual(LiftChartBuilder.summarize(rows: [], range: .all, today: F.today, engine: nil), .empty)
        XCTAssertTrue(VolumeSummaryBuilder.build(weeklyVolume: [], rules: nil, engine: nil, today: F.today).isEmpty)
        XCTAssertTrue(BodyTrendBuilder.smoothed(points: []).isEmpty)
        XCTAssertNil(BodyTrendBuilder.linearTrend(points: []))
        XCTAssertNil(BodyTrendBuilder.average(points: []))
        XCTAssertTrue(WorkoutHistoryMapper.map(workouts: [], sessions: [], days: [], timeZone: TestData.utc).isEmpty)
    }

    @MainActor
    func testProgressModelLoadsLiftsAndWorkoutHistoryFilter() async {
        let backend = FakeTrainingBackend()
        backend.liftHistoryByExercise["ex-bench"] = [
            LiftHistoryRow(sessionID: "s1", date: TestData.day("2026-02-20"), exerciseID: "ex-bench", setNo: 1, weight: 60, unit: .kg, reps: 8),
        ]
        let strength = HealthWorkout(
            id: UUID(), activityName: "Traditional Strength", symbolName: "figure.strengthtraining.traditional",
            isStrength: true, start: TestData.at("2026-03-01T17:00:00Z"), end: TestData.at("2026-03-01T17:50:00Z"),
            duration: 3000, activeKilocalories: 310, basalKilocalories: 60, avgHeartRate: 125, maxHeartRate: 152, sourceDevice: "Apple Watch"
        )
        let walk = HealthWorkout(
            id: UUID(), activityName: "Walking", symbolName: "figure.walk",
            isStrength: false, start: TestData.at("2026-03-02T08:00:00Z"), end: TestData.at("2026-03-02T08:30:00Z"),
            duration: 1800, activeKilocalories: 120, basalKilocalories: 35, avgHeartRate: 98, maxHeartRate: 112, sourceDevice: "Apple Watch"
        )
        let store = makeTrainingStore(backend)
        let health = FakeHistoryHealthSource(historyWorkouts: [strength, walk])
        let model = ProgressModel(store: store, health: health)

        await model.appear()
        XCTAssertEqual(model.activeLift?.id, "ex-bench")
        XCTAssertEqual(model.liftSummary.exposures.count, 1)

        model.section = .history
        await model.loadCurrentSection()
        XCTAssertEqual(model.filteredHistoryItems.count, 2)

        model.historyFilter = .strength
        XCTAssertEqual(model.filteredHistoryItems.map(\.workout.id), [strength.id])
    }
}

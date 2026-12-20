import XCTest
@testable import GymCoachCore

final class WeighInsTests: XCTestCase {
    private func sample(_ day: String, _ value: Double, _ unit: WeightUnit = .kg, at time: String = "T07:00:00-05:00") -> WeightSample {
        WeightSample(date: Fixture.day(day), value: value, unit: unit, recordedAt: Fixture.instant(day + time))
    }

    private func row(_ day: String, _ weight: Double?, _ unit: WeightUnit?) -> BodyMetricRow {
        BodyMetricRow(date: Fixture.day(day), weight: weight, unit: unit)
    }

    func testOneWeighInPerDayKeepsTheLatest() {
        let samples = [
            sample("2026-03-02", 71.4, at: "T07:00:00-05:00"),
            sample("2026-03-02", 72.1, at: "T21:00:00-05:00"),
            sample("2026-03-02", 71.8, at: "T12:00:00-05:00"),
            sample("2026-03-01", 71.0),
        ]
        let reduced = WeighIns.latestPerDay(samples)
        XCTAssertEqual(reduced.map(\.date), [Fixture.day("2026-03-01"), Fixture.day("2026-03-02")])
        XCTAssertEqual(reduced.map(\.value), [71.0, 72.1])
    }

    func testSampleDateIsTheLocalDate() {
        let late = WeightSample(recordedAt: Fixture.instant("2026-03-03T04:30:00Z"), value: 71.2, unit: .kg, timeZone: Fixture.newYork)
        XCTAssertEqual(late.date, Fixture.day("2026-03-02"))
    }

    func testNewWeighInsAddsAlreadyLoggedAndDisagree() {
        let existing = [
            row("2026-03-01", 71.0, .kg),
            row("2026-03-02", 71.0, .kg),
            row("2026-03-03", 157.0, .lb),
        ]
        let read = [
            sample("2026-03-01", 71.04),
            sample("2026-03-02", 71.3),
            sample("2026-03-03", 71.2),
            sample("2026-03-04", 70.9),
        ]
        let plan = WeighIns.newWeighIns(read: read, existing: existing)
        XCTAssertEqual(plan.add.map(\.date), [Fixture.day("2026-03-04")])
        XCTAssertEqual(plan.alreadyLogged.map(\.date), ["2026-03-01", "2026-03-02", "2026-03-03"].map(Fixture.day))
        XCTAssertEqual(plan.disagree, [
            WeighInDisagreement(date: Fixture.day("2026-03-02"), stored: 71.0, read: 71.3, unit: .kg),
        ])
    }

    func testDifferentUnitsAreNeverCompared() {
        let plan = WeighIns.newWeighIns(read: [sample("2026-03-03", 71.2, .kg)], existing: [row("2026-03-03", 157.0, .lb)])
        XCTAssertEqual(plan.add, [])
        XCTAssertEqual(plan.alreadyLogged.count, 1)
        XCTAssertEqual(plan.disagree, [])
    }

    func testDisagreeInPounds() {
        let plan = WeighIns.newWeighIns(read: [sample("2026-03-03", 158.2, .lb)], existing: [row("2026-03-03", 157.0, .lb)])
        XCTAssertEqual(plan.disagree.map(\.unit), [.lb])
        XCTAssertEqual(plan.disagree.map(\.stored), [157.0])
    }

    func testStoredRowWithNoWeightReadsAsZeroLikeTheWebApp() {
        let plan = WeighIns.newWeighIns(read: [sample("2026-03-03", 71.2)], existing: [row("2026-03-03", nil, .kg)])
        XCTAssertEqual(plan.disagree, [WeighInDisagreement(date: Fixture.day("2026-03-03"), stored: 0, read: 71.2, unit: .kg)])
        let noUnit = WeighIns.newWeighIns(read: [sample("2026-03-03", 71.2)], existing: [row("2026-03-03", nil, nil)])
        XCTAssertEqual(noUnit.disagree, [])
        XCTAssertEqual(noUnit.alreadyLogged.count, 1)
    }

    func testNothingExisting() {
        let plan = WeighIns.newWeighIns(read: [sample("2026-03-04", 70.9)], existing: [])
        XCTAssertEqual(plan.add.count, 1)
        XCTAssertEqual(plan.alreadyLogged, [])
    }

    func testInsertEncodesBodyMetricsColumns() throws {
        let insert = BodyMetricInsert(sample("2026-03-04", 70.9), id: "00000000-0000-4000-8000-00000000f001")
        XCTAssertEqual(try Fixture.json(insert), #"{"date":"2026-03-04","id":"00000000-0000-4000-8000-00000000f001","notes":null,"unit":"kg","weight":70.9}"#)
    }

    func testEachInsertGetsItsOwnClientID() {
        let first = BodyMetricInsert(sample("2026-03-04", 70.9))
        let second = BodyMetricInsert(sample("2026-03-04", 70.9))
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.id, first.id.lowercased())
    }

    func testRowDecodesNumericWeight() throws {
        let json = #"[{"id":"b1","date":"2026-03-01","weight":71.5,"unit":"kg","notes":null},{"id":"b2","date":"2026-03-02","weight":"157.25","unit":"lb","notes":"fabricated"}]"#
        let rows = try JSONDecoder().decode([BodyMetricRow].self, from: Data(json.utf8))
        XCTAssertEqual(rows.map(\.weight), [71.5, 157.25])
        XCTAssertEqual(rows.map(\.unit), [.kg, .lb])
    }
}

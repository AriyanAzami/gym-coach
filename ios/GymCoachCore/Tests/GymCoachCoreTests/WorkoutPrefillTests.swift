import XCTest
@testable import GymCoachCore

final class WorkoutPrefillTests: XCTestCase {
    private let base = URL(string: "https://example.github.io/gym-coach/")!

    private let full = WorkoutSummary(
        durationMin: 36.8,
        activeCalories: 312.6,
        totalCalories: 398.4,
        avgHR: 121.5,
        peakHR: 158.2,
        effort1to10: 7,
        zoneMinutes: [3: 15, 1: 4, 2: 11, 4: 0, 6: 2]
    )

    func testExactQueryString() throws {
        let url = try XCTUnwrap(WorkoutPrefill.url(base: base, summary: full))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery
        XCTAssertEqual(
            query,
            "duration_min=37&calories=313&avg_hr=122&peak_hr=158&effort_1_10=7&hr_zones=z1:4%20z2:11%20z3:15&watch=Total%20Calories%20398"
        )
        XCTAssertTrue(url.absoluteString.hasPrefix("https://example.github.io/gym-coach/?duration_min=37&"))
    }

    func testZonesText() {
        XCTAssertEqual(WorkoutPrefill.zonesText([2: 12, 1: 3, 5: 1]), "z1:3 z2:12 z5:1")
        XCTAssertEqual(WorkoutPrefill.zonesText([0: 4, 6: 3, 2: 0]), nil)
        XCTAssertEqual(WorkoutPrefill.zonesText([:]), nil)
    }

    func testNilFieldsAreOmitted() throws {
        let url = try XCTUnwrap(WorkoutPrefill.url(base: base, summary: WorkoutSummary(durationMin: 45)))
        XCTAssertEqual(url.absoluteString, "https://example.github.io/gym-coach/?duration_min=45")
    }

    func testEmptySummaryLeavesTheBaseURL() throws {
        let url = try XCTUnwrap(WorkoutPrefill.url(base: base, summary: WorkoutSummary()))
        XCTAssertEqual(url.absoluteString, "https://example.github.io/gym-coach/")
    }

    func testOutOfRangeValuesAreOmitted() {
        let items = WorkoutPrefill.queryItems(for: WorkoutSummary(avgHR: 0, peakHR: -3, effort1to10: 11))
        XCTAssertEqual(items, [])
        let effortLow = WorkoutPrefill.queryItems(for: WorkoutSummary(effort1to10: 0.4))
        XCTAssertEqual(effortLow, [])
    }

    func testRoundsHalfUpLikeMathRound() {
        let items = WorkoutPrefill.queryItems(for: WorkoutSummary(durationMin: 40.5, activeCalories: 299.49))
        XCTAssertEqual(items, [
            URLQueryItem(name: "duration_min", value: "41"),
            URLQueryItem(name: "calories", value: "299"),
        ])
    }

    func testExistingQueryAndFragmentAreKeptButStaleAliasesReplaced() throws {
        let start = URL(string: "https://example.github.io/gym-coach/?tab=today&duration=10&cal=5#workout")!
        let url = try XCTUnwrap(WorkoutPrefill.url(base: start, summary: WorkoutSummary(durationMin: 45)))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.percentEncodedQuery, "tab=today&duration_min=45")
        XCTAssertEqual(components.fragment, "workout")
    }
}

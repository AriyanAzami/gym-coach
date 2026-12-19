import XCTest
@testable import GymCoachCore

final class LocalDateTests: XCTestCase {
    func testSameInstantIsADifferentDateInEachZone() {
        let instant = Fixture.instant("2026-03-02T03:30:00Z")
        XCTAssertEqual(LocalDate(instant, timeZone: Fixture.newYork).description, "2026-03-01")
        XCTAssertEqual(LocalDate(instant, timeZone: Fixture.utc).description, "2026-03-02")
        XCTAssertEqual(LocalDate(instant, timeZone: Fixture.tokyo).description, "2026-03-02")
    }

    func testMidnightBelongsToTheNewDay() {
        let before = Fixture.instant("2026-03-01T23:59:59-05:00")
        let at = Fixture.instant("2026-03-02T00:00:00-05:00")
        XCTAssertEqual(LocalDate(before, timeZone: Fixture.newYork), Fixture.day("2026-03-01"))
        XCTAssertEqual(LocalDate(at, timeZone: Fixture.newYork), Fixture.day("2026-03-02"))
    }

    func testCalendarInitUsesItsTimeZone() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Fixture.tokyo
        let instant = Fixture.instant("2026-03-01T20:00:00Z")
        XCTAssertEqual(LocalDate(instant, calendar: cal).description, "2026-03-02")
    }

    func testParsingRejectsMalformedAndImpossibleDates() {
        XCTAssertNil(LocalDate("2026-02-30"))
        XCTAssertNil(LocalDate("2026-2-03"))
        XCTAssertNil(LocalDate("2026-03-02T00:00:00Z"))
        XCTAssertNil(LocalDate(""))
        XCTAssertEqual(LocalDate("2028-02-29")?.description, "2028-02-29")
    }

    func testArithmeticAndISOWeek() {
        XCTAssertEqual(Fixture.day("2026-02-28").adding(days: 1), Fixture.day("2026-03-01"))
        XCTAssertEqual(Fixture.day("2026-03-01").adding(days: -1), Fixture.day("2026-02-28"))
        XCTAssertEqual(Fixture.day("2026-03-02").days(until: Fixture.day("2026-03-15")), 13)
        XCTAssertEqual(Fixture.day("2026-03-01").isoWeekday, 7)
        XCTAssertEqual(Fixture.day("2026-03-01").isoWeekStart, Fixture.day("2026-02-23"))
        XCTAssertEqual(Fixture.day("2026-03-02").isoWeekStart, Fixture.day("2026-03-02"))
        XCTAssertEqual(Fixture.day("2026-03-07").isoWeekStart, Fixture.day("2026-03-02"))
    }

    func testStartOfDayOnADSTChange() {
        let start = Fixture.day("2026-03-08").startOfDay(in: Fixture.newYork)
        XCTAssertEqual(start, Fixture.instant("2026-03-08T00:00:00-05:00"))
        let next = Fixture.day("2026-03-09").startOfDay(in: Fixture.newYork)
        XCTAssertEqual(next.timeIntervalSince(start), 23 * 3600)
    }

    func testCodableAsString() throws {
        struct Box: Codable, Equatable { let date: LocalDate }
        let json = try Fixture.json(Box(date: Fixture.day("2026-03-02")))
        XCTAssertEqual(json, #"{"date":"2026-03-02"}"#)
        XCTAssertEqual(try JSONDecoder().decode(Box.self, from: Data(json.utf8)), Box(date: Fixture.day("2026-03-02")))
        XCTAssertThrowsError(try JSONDecoder().decode(Box.self, from: Data(#"{"date":"2026-13-01"}"#.utf8)))
    }

    func testOrdering() {
        XCTAssertLessThan(Fixture.day("2026-02-28"), Fixture.day("2026-03-01"))
        XCTAssertLessThan(Fixture.day("2025-12-31"), Fixture.day("2026-01-01"))
    }
}

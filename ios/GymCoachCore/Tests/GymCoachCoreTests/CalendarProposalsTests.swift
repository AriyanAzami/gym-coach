import XCTest
@testable import GymCoachCore

final class CalendarProposalsTests: XCTestCase {
    private let tz = Fixture.newYork
    private let today = Fixture.day("2026-03-02")
    private let chosen: Set<String> = ["personal", "work"]

    private func allDay(_ title: String, _ start: String, _ endExclusive: String, calendar: String = "personal") -> CalendarEvent {
        CalendarEvent(
            title: title,
            start: Fixture.day(start).startOfDay(in: tz),
            end: Fixture.day(endExclusive).startOfDay(in: tz),
            isAllDay: true,
            calendarID: calendar
        )
    }

    private func timed(_ title: String, _ start: String, _ end: String, calendar: String = "work") -> CalendarEvent {
        CalendarEvent(title: title, start: Fixture.instant(start), end: Fixture.instant(end), isAllDay: false, calendarID: calendar)
    }

    private func propose(_ events: [CalendarEvent], keywords: [String] = ["exam", "flight"], threshold: Double? = nil, weeks: Int = 2) -> [ProposedWindow] {
        CalendarProposals.propose(
            events: events,
            calendarIDs: chosen,
            today: today,
            weeksAhead: weeks,
            settings: ProposalSettings(blockingKeywords: keywords, busyHoursThreshold: threshold),
            timeZone: tz
        )
    }

    func testAllDayEndDateIsExclusive() {
        let windows = propose([allDay("Final Exam", "2026-03-04", "2026-03-05")])
        XCTAssertEqual(windows, [
            ProposedWindow(
                kind: .noTraining,
                startsOn: Fixture.day("2026-03-04"),
                endsOn: Fixture.day("2026-03-04"),
                reason: "Final Exam",
                sourceEventTitles: ["Final Exam"]
            ),
        ])
        XCTAssertNil(windows[0].sessionsPerWeek)
        XCTAssertNil(windows[0].maxSessionMin)
    }

    func testAllDayEndingJustBeforeMidnightStaysOnItsDay() {
        let event = CalendarEvent(
            title: "exam",
            start: Fixture.instant("2026-03-04T00:00:00-05:00"),
            end: Fixture.instant("2026-03-04T23:59:59-05:00"),
            isAllDay: true,
            calendarID: "personal"
        )
        let windows = propose([event])
        XCTAssertEqual(windows.map(\.startsOn), [Fixture.day("2026-03-04")])
        XCTAssertEqual(windows.map(\.endsOn), [Fixture.day("2026-03-04")])
    }

    func testMultiDayExam() {
        let windows = propose([allDay("Exam week", "2026-03-09", "2026-03-12")])
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(windows[0].startsOn, Fixture.day("2026-03-09"))
        XCTAssertEqual(windows[0].endsOn, Fixture.day("2026-03-11"))
        XCTAssertEqual(windows[0].kind, .noTraining)
    }

    func testTimedBlockingEventCoversEveryLocalDateItTouches() {
        let windows = propose([timed("Flight out", "2026-03-06T22:00:00-05:00", "2026-03-07T03:00:00-05:00", calendar: "personal")])
        XCTAssertEqual(windows.map(\.startsOn), [Fixture.day("2026-03-06")])
        XCTAssertEqual(windows.map(\.endsOn), [Fixture.day("2026-03-07")])
    }

    func testKeywordsMatchCaseInsensitivelyAndBlankKeywordsMatchNothing() {
        XCTAssertEqual(propose([allDay("FINAL EXAM", "2026-03-04", "2026-03-05")], keywords: ["Exam"]).count, 1)
        XCTAssertEqual(propose([allDay("Dentist", "2026-03-04", "2026-03-05")], keywords: ["", "  "]).count, 0)
        XCTAssertEqual(propose([allDay("Exam", "2026-03-04", "2026-03-05")], keywords: []).count, 0)
    }

    func testOverlappingAndAdjacentWindowsMerge() {
        let windows = propose([
            allDay("Exam A", "2026-03-04", "2026-03-05"),
            allDay("Exam B", "2026-03-05", "2026-03-06"),
            timed("Flight home", "2026-03-05T18:00:00-05:00", "2026-03-05T21:00:00-05:00", calendar: "personal"),
            allDay("Exam C", "2026-03-10", "2026-03-11"),
        ])
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(windows[0].startsOn, Fixture.day("2026-03-04"))
        XCTAssertEqual(windows[0].endsOn, Fixture.day("2026-03-05"))
        XCTAssertEqual(windows[0].sourceEventTitles, ["Exam A", "Exam B", "Flight home"])
        XCTAssertEqual(windows[0].reason, "Exam A, Exam B, Flight home")
        XCTAssertEqual(windows[1].startsOn, Fixture.day("2026-03-10"))
        XCTAssertEqual(windows[1].sourceEventTitles, ["Exam C"])
    }

    func testOnlyChosenCalendarsCount() {
        XCTAssertEqual(propose([allDay("Exam", "2026-03-04", "2026-03-05", calendar: "shared-family")]).count, 0)
    }

    func testWindowsAreClippedToTheHorizon() {
        let windows = propose([
            allDay("Exam season", "2026-02-25", "2026-03-04"),
            allDay("Exam later", "2026-03-14", "2026-03-20"),
            allDay("Exam far away", "2026-04-01", "2026-04-02"),
        ])
        XCTAssertEqual(windows.map(\.startsOn), [Fixture.day("2026-03-02"), Fixture.day("2026-03-14")])
        XCTAssertEqual(windows.map(\.endsOn), [Fixture.day("2026-03-03"), Fixture.day("2026-03-15")])
    }

    func testBusyHoursMergeOverlappingEvents() {
        let windows = propose([
            timed("Shift", "2026-03-02T09:00:00-05:00", "2026-03-02T17:00:00-05:00"),
            timed("Late meeting", "2026-03-02T16:00:00-05:00", "2026-03-02T18:00:00-05:00"),
            timed("Shift", "2026-03-03T09:00:00-05:00", "2026-03-03T17:00:00-05:00"),
            timed("Short call", "2026-03-10T10:00:00-04:00", "2026-03-10T12:00:00-04:00"),
        ], threshold: 10)
        XCTAssertEqual(windows, [
            ProposedWindow(
                kind: .busy,
                startsOn: Fixture.day("2026-03-02"),
                endsOn: Fixture.day("2026-03-08"),
                sessionsPerWeek: nil,
                maxSessionMin: nil,
                reason: "17 h of calendar events this week",
                sourceEventTitles: ["Shift", "Late meeting"],
                busyHours: 17
            ),
        ])
    }

    func testBusyHoursSplitAtTheWeekBoundary() {
        let windows = propose([
            timed("Night shift", "2026-03-08T20:00:00-04:00", "2026-03-09T04:30:00-04:00"),
        ], threshold: 3)
        XCTAssertEqual(windows.map(\.startsOn), [Fixture.day("2026-03-02"), Fixture.day("2026-03-09")])
        XCTAssertEqual(windows.map(\.busyHours), [4, 4.5])
        XCTAssertEqual(windows.map(\.reason), ["4 h of calendar events this week", "4.5 h of calendar events this week"])
        XCTAssertEqual(windows[1].endsOn, Fixture.day("2026-03-15"))
    }

    func testNoBusyProposalsWhenThresholdIsNil() {
        let windows = propose([
            timed("Shift", "2026-03-02T06:00:00-05:00", "2026-03-02T22:00:00-05:00"),
            timed("Shift", "2026-03-03T06:00:00-05:00", "2026-03-03T22:00:00-05:00"),
            allDay("Exam", "2026-03-05", "2026-03-06"),
        ], threshold: nil)
        XCTAssertEqual(windows.map(\.kind), [.noTraining])
    }

    func testBusyHoursIgnoreAllDayAndBlockingEvents() {
        let windows = propose([
            allDay("Public holiday", "2026-03-02", "2026-03-03"),
            timed("Exam", "2026-03-04T09:00:00-05:00", "2026-03-04T21:00:00-05:00", calendar: "personal"),
            timed("Shift", "2026-03-05T09:00:00-05:00", "2026-03-05T11:00:00-05:00"),
        ], threshold: 1)
        let busy = windows.filter { $0.kind == .busy }
        XCTAssertEqual(busy.map(\.busyHours), [2])
        XCTAssertEqual(busy.first?.sourceEventTitles, ["Shift"])
    }

    func testBusyWeekMustExceedThreshold() {
        let events = [timed("Shift", "2026-03-02T09:00:00-05:00", "2026-03-02T17:00:00-05:00")]
        XCTAssertEqual(propose(events, threshold: 8).count, 0)
        XCTAssertEqual(propose(events, threshold: 7.5).count, 1)
    }

    func testNoWeeksMeansNoProposals() {
        XCTAssertEqual(propose([allDay("Exam", "2026-03-04", "2026-03-05")], weeks: 0), [])
    }
}

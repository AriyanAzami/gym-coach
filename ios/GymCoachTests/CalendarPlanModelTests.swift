import GymCoachCore
import XCTest
@testable import GymCoach

@MainActor
private struct FakeCalendarSource: CalendarSource {
    var status: CalendarAccess = .granted
    var calendarList: [CalendarInfo] = []
    var eventList: [CalendarEvent] = []

    func accessStatus() -> CalendarAccess { status }
    func requestAccess() async throws -> Bool { status == .granted }
    func calendars() async -> [CalendarInfo] { calendarList }

    func events(calendarIDs: Set<String>, from start: Date, to end: Date) async -> [CalendarEvent] {
        eventList.filter { calendarIDs.contains($0.calendarID) && $0.end > start && $0.start < end }
    }
}

private let now = TestData.at("2026-03-02T08:00:00Z")

private let events = [
    CalendarEvent(title: "Exam: statistics", start: TestData.at("2026-03-04T00:00:00Z"), end: TestData.at("2026-03-05T00:00:00Z"), isAllDay: true, calendarID: "cal-school"),
    CalendarEvent(title: "Shift", start: TestData.at("2026-03-10T09:00:00Z"), end: TestData.at("2026-03-10T17:00:00Z"), isAllDay: false, calendarID: "cal-work"),
    CalendarEvent(title: "Shift", start: TestData.at("2026-03-11T09:00:00Z"), end: TestData.at("2026-03-11T17:00:00Z"), isAllDay: false, calendarID: "cal-work"),
    CalendarEvent(title: "Exam: algebra", start: TestData.at("2026-03-12T09:00:00Z"), end: TestData.at("2026-03-12T11:00:00Z"), isAllDay: false, calendarID: "cal-school"),
    CalendarEvent(title: "Exam: unchosen calendar", start: TestData.at("2026-03-06T09:00:00Z"), end: TestData.at("2026-03-06T11:00:00Z"), isAllDay: false, calendarID: "cal-other"),
]

final class CalendarPlanModelTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "CalendarPlanModelTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    @MainActor
    private func makeModel(
        transport: RecordingTransport = RecordingTransport(),
        source: FakeCalendarSource = FakeCalendarSource(eventList: events),
        tokenProvider: @escaping @MainActor () async throws -> SessionToken = { TestData.token() },
        saves: Box<Int> = Box(0)
    ) -> CalendarPlanModel {
        CalendarPlanModel(
            source: source,
            defaults: defaults,
            tokenProvider: tokenProvider,
            makeREST: { SupabaseREST(config: TestData.config, accessToken: $0, transport: transport) },
            now: { now },
            timeZone: TestData.utc,
            onSaved: { saves.value += 1 }
        )
    }

    @MainActor
    private func configure(_ model: CalendarPlanModel) async {
        model.selectedCalendarIDs = ["cal-school", "cal-work"]
        model.weeksAhead = 2
        model.addKeyword("exam")
        model.settings.busyHoursThreshold = 10
        await model.start()
    }

    @MainActor
    func testNothingIsBakedInBeforeTheOwnerChooses() {
        let model = makeModel()
        XCTAssertEqual(model.settings, ProposalSettings())
        XCTAssertEqual(model.selectedCalendarIDs, [])
        XCTAssertTrue(CalendarPlanModel.weeksRange.contains(model.weeksAhead))
    }

    @MainActor
    func testSettingsPersistAcrossModels() {
        let first = makeModel()
        first.selectedCalendarIDs = ["cal-school", "cal-work"]
        first.weeksAhead = 6
        first.addKeyword("Exam")
        first.addKeyword("  exam ")
        first.addKeyword("Travel")
        first.addKeyword("   ")
        first.settings.busyHoursThreshold = 12.5

        let second = makeModel()
        XCTAssertEqual(second.selectedCalendarIDs, ["cal-school", "cal-work"])
        XCTAssertEqual(second.weeksAhead, 6)
        XCTAssertEqual(second.settings, ProposalSettings(blockingKeywords: ["Exam", "Travel"], busyHoursThreshold: 12.5))

        second.removeKeywords(at: [0])
        second.settings.busyHoursThreshold = nil
        let third = makeModel()
        XCTAssertEqual(third.settings, ProposalSettings(blockingKeywords: ["Travel"], busyHoursThreshold: nil))
    }

    @MainActor
    func testFindWindowsProposesFromChosenCalendarsAndLoadsExisting() async throws {
        let transport = RecordingTransport([TestData.json("[]")])
        let model = makeModel(transport: transport)
        await configure(model)
        await model.findWindows()

        XCTAssertNil(model.message)
        XCTAssertEqual(model.rows.map(\.window.kind), [.noTraining, .busy, .noTraining])
        XCTAssertEqual(model.rows.map(\.window.startsOn), [TestData.day("2026-03-04"), TestData.day("2026-03-09"), TestData.day("2026-03-12")])
        XCTAssertEqual(model.rows.map(\.window.endsOn), [TestData.day("2026-03-04"), TestData.day("2026-03-15"), TestData.day("2026-03-12")])
        XCTAssertEqual(model.rows[1].window.busyHours, 16)
        XCTAssertEqual(model.rows.map(\.isSelected), [true, true, true])

        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.method, "GET")
        XCTAssertEqual(requests.first?.url.path(), "/rest/v1/availability")
        XCTAssertEqual(requests.first?.headers["Authorization"], "Bearer test-access-token")
        XCTAssertEqual(requests.first.map(TestData.query), [
            "select=id,starts_on,ends_on,sessions_per_week,max_session_min,reason",
            "starts_on=lte.2026-03-15",
            "ends_on=gte.2026-03-02",
            "order=starts_on.asc",
        ])
    }

    @MainActor
    func testBusyWeekStartsSelectedButBlocksSaveUntilCapped() async throws {
        let transport = RecordingTransport([TestData.json("[]")])
        let model = makeModel(transport: transport)
        await configure(model)
        await model.findWindows()

        let busy = try XCTUnwrap(model.rows.firstIndex { $0.window.kind == .busy })
        XCTAssertTrue(model.rows[busy].isSelected)
        XCTAssertEqual(model.problem(for: model.rows[busy]), "Set sessions per week or mark No training")
        XCTAssertFalse(model.canSave)
        XCTAssertNotNil(model.saveBlockedReason)
        XCTAssertTrue(model.rows.filter { $0.window.kind == .noTraining }.allSatisfy(\.isSelected))

        model.rows[busy].window.sessionsPerWeek = 2
        XCTAssertNil(model.problem(for: model.rows[busy]))
        XCTAssertNil(model.saveBlockedReason)
        XCTAssertTrue(model.canSave)
    }

    @MainActor
    func testBusyProposalCannotBeSavedUntilCappedOrMarkedNoTraining() async throws {
        let transport = RecordingTransport([TestData.json("[]")])
        let model = makeModel(transport: transport)
        await configure(model)
        await model.findWindows()
        for index in model.rows.indices { model.rows[index].isSelected = false }

        let busy = try XCTUnwrap(model.rows.firstIndex { $0.window.kind == .busy })
        model.rows[busy].isSelected = true
        XCTAssertFalse(model.canSave)
        XCTAssertNotNil(model.rows[busy].problem)

        await model.saveSelected()
        let afterBlockedSave = await transport.requests.count
        XCTAssertEqual(afterBlockedSave, 1)

        model.rows[busy].window.sessionsPerWeek = 2
        XCTAssertNil(model.rows[busy].problem)
        XCTAssertTrue(model.canSave)

        model.rows[busy].window.sessionsPerWeek = nil
        XCTAssertFalse(model.canSave)
        model.rows[busy].markedNoTraining = true
        XCTAssertTrue(model.canSave)
        XCTAssertNil(try model.rows[busy].insert().sessionsPerWeek)
    }

    @MainActor
    func testProposalOverlappingAnExistingWindowStartsUnselected() async throws {
        let existing = #"[{"id":"a1","starts_on":"2026-03-03","ends_on":"2026-03-04","sessions_per_week":null,"max_session_min":null,"reason":"Fabricated trip"}]"#
        let model = makeModel(transport: RecordingTransport([TestData.json(existing)]))
        await configure(model)
        await model.findWindows()

        XCTAssertEqual(model.rows.map(\.isSelected), [false, true, true])
        XCTAssertEqual(model.overlapping(model.rows[0]).map(\.id), ["a1"])
        XCTAssertEqual(model.overlapping(model.rows[2]).map(\.id), [])
    }

    @MainActor
    func testSaveIsBlockedWhileASelectedRowOverlapsASavedWindow() async throws {
        let existing = #"[{"id":"a1","starts_on":"2026-03-03","ends_on":"2026-03-04","sessions_per_week":null,"max_session_min":null,"reason":"Fabricated trip"}]"#
        let transport = RecordingTransport([TestData.json(existing)])
        let model = makeModel(transport: transport)
        await configure(model)
        await model.findWindows()
        model.rows[1].window.sessionsPerWeek = 2
        XCTAssertTrue(model.canSave)

        model.rows[0].isSelected = true
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(model.problem(for: model.rows[0])?.hasPrefix("Overlaps a window already saved"), true)
        XCTAssertEqual(model.saveBlockedReason, "Save is off: 1 selected window needs attention. Fix it or leave it unselected.")

        await model.saveSelected()
        let count = await transport.requests.count
        XCTAssertEqual(count, 1)

        model.rows[0].window.startsOn = TestData.day("2026-03-05")
        model.rows[0].window.endsOn = TestData.day("2026-03-05")
        XCTAssertNil(model.problem(for: model.rows[0]))
        XCTAssertTrue(model.canSave)
    }

    @MainActor
    func testSaveRefusesRowsThatOverlapAWindowSavedMeanwhile() async throws {
        let savedMeanwhile = #"[{"id":"m1","starts_on":"2026-03-04","ends_on":"2026-03-04","sessions_per_week":null,"max_session_min":null,"reason":"Fabricated note"}]"#
        let inserted = #"""
        [{"id":"n1","starts_on":"2026-03-09","ends_on":"2026-03-15","sessions_per_week":3,"max_session_min":null,"reason":"Long shifts"},
         {"id":"n2","starts_on":"2026-03-12","ends_on":"2026-03-12","sessions_per_week":null,"max_session_min":null,"reason":"Exam: algebra"}]
        """#
        let transport = RecordingTransport([TestData.json("[]"), TestData.json(savedMeanwhile), TestData.json(inserted, status: 201)])
        let saves = Box(0)
        let model = makeModel(transport: transport, saves: saves)
        await configure(model)
        await model.findWindows()
        model.rows[1].window.sessionsPerWeek = 3
        XCTAssertTrue(model.canSave)

        await model.saveSelected()

        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.method), ["GET", "GET", "POST"])
        XCTAssertEqual(TestData.query(requests[1]), [
            "select=id,starts_on,ends_on,sessions_per_week,max_session_min,reason",
            "starts_on=lte.2026-03-15",
            "ends_on=gte.2026-03-02",
            "order=starts_on.asc",
        ])
        XCTAssertEqual(try TestData.bodyRows(requests[2]).map { $0["starts_on"] as? String }, ["2026-03-09", "2026-03-12"])

        XCTAssertEqual(model.savedCount, 2)
        XCTAssertEqual(saves.value, 1)
        XCTAssertEqual(model.message, "1 window was not saved: it overlaps a window saved meanwhile.")
        XCTAssertEqual(model.rows.map(\.window.startsOn), [TestData.day("2026-03-04")])
        XCTAssertEqual(model.overlapping(model.rows[0]).map(\.id), ["m1"])
        XCTAssertFalse(model.canSave)
    }

    @MainActor
    func testSaveSendsExactlyTheSelectedRows() async throws {
        let inserted = #"""
        [{"id":"n1","starts_on":"2026-03-04","ends_on":"2026-03-04","sessions_per_week":null,"max_session_min":null,"reason":"Exam: statistics"},
         {"id":"n2","starts_on":"2026-03-09","ends_on":"2026-03-15","sessions_per_week":3,"max_session_min":45,"reason":"Long shifts"}]
        """#
        let transport = RecordingTransport([TestData.json("[]"), TestData.json("[]"), TestData.json(inserted, status: 201)])
        let saves = Box(0)
        let model = makeModel(transport: transport, saves: saves)
        await configure(model)
        await model.findWindows()

        XCTAssertTrue(model.rows[1].isSelected)
        model.rows[1].window.sessionsPerWeek = 3
        model.rows[1].window.maxSessionMin = 45
        model.rows[1].window.reason = "Long shifts"
        model.rows[2].isSelected = false
        XCTAssertTrue(model.canSave)

        await model.saveSelected()

        XCTAssertNil(model.message)
        XCTAssertEqual(model.savedCount, 2)
        XCTAssertEqual(saves.value, 1)
        XCTAssertEqual(model.rows.map(\.window.startsOn), [TestData.day("2026-03-12")])

        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.method), ["GET", "GET", "POST"])
        let post = requests[2]
        XCTAssertEqual(post.url.path(), "/rest/v1/availability")
        XCTAssertEqual(post.headers["Authorization"], "Bearer test-access-token")
        let rows = try TestData.bodyRows(post)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map { $0["starts_on"] as? String }, ["2026-03-04", "2026-03-09"])
        XCTAssertEqual(rows.map { $0["ends_on"] as? String }, ["2026-03-04", "2026-03-15"])
        XCTAssertTrue(rows[0]["sessions_per_week"] is NSNull)
        XCTAssertEqual(rows[1]["sessions_per_week"] as? Double, 3)
        XCTAssertEqual(rows[1]["max_session_min"] as? Int, 45)
        XCTAssertEqual(rows[1]["reason"] as? String, "Long shifts")
    }

    @MainActor
    func testASaveWhoseReplyWasLostIsRecognisedOnTheNextTap() async throws {
        let transport = RecordingTransport([TestData.json("[]"), TestData.json("[]"),
                                            TestData.json(#"{"message":"upstream timeout"}"#, status: 504)])
        let saves = Box(0)
        let model = makeModel(transport: transport, saves: saves)
        await configure(model)
        await model.findWindows()
        model.rows[1].isSelected = false
        model.rows[2].isSelected = false
        let rowID = model.rows[0].rowID

        await model.saveSelected()
        XCTAssertNil(model.savedCount)
        let lastRequest = await transport.requests.last
        let firstPost = try XCTUnwrap(lastRequest)
        XCTAssertEqual(try TestData.bodyRows(firstPost).map { $0["id"] as? String }, [rowID])

        let landed = #"[{"id":"\#(rowID)","starts_on":"2026-03-04","ends_on":"2026-03-04","sessions_per_week":null,"max_session_min":null,"reason":"Exam: statistics"}]"#
        await transport.enqueue(TestData.json(landed))
        await model.saveSelected()

        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.method), ["GET", "GET", "POST", "GET"])
        XCTAssertNil(model.message)
        XCTAssertEqual(model.savedCount, 1)
        XCTAssertEqual(saves.value, 1)
        XCTAssertEqual(model.rows.map(\.window.startsOn), [TestData.day("2026-03-09"), TestData.day("2026-03-12")])
    }

    @MainActor
    func testSignedOutShowsMessageAndProposesNothing() async {
        let transport = RecordingTransport()
        let model = makeModel(transport: transport, tokenProvider: { throw SessionBridgeError.signedOut })
        await configure(model)
        await model.findWindows()

        XCTAssertEqual(model.message, "Sign in on the web app first.")
        XCTAssertEqual(model.rows, [])
        XCTAssertFalse(model.canSave)
        let count = await transport.requests.count
        XCTAssertEqual(count, 0)
    }

    @MainActor
    func testDeniedAccessFindsNothing() async {
        let transport = RecordingTransport()
        let model = makeModel(transport: transport, source: FakeCalendarSource(status: .denied, eventList: events))
        await configure(model)
        await model.findWindows()

        XCTAssertEqual(model.access, .denied)
        XCTAssertEqual(model.rows, [])
        let count = await transport.requests.count
        XCTAssertEqual(count, 0)
    }
}

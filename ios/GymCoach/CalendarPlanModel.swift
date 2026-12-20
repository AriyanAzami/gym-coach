import Foundation
import GymCoachCore
import Observation

struct ProposalRow: Identifiable, Hashable {
    let id = UUID()
    var window: ProposedWindow
    var isSelected: Bool
    /// A busy week the owner chose to make a no-training window instead of capping.
    var markedNoTraining = false

    init(window: ProposedWindow, isSelected: Bool) {
        self.window = window
        self.isSelected = isSelected
    }

    /// The database id this row is saved under. It stays the same across
    /// Save taps, so a save whose reply was lost is recognised next time.
    var rowID: String {
        id.uuidString.lowercased()
    }

    func insert() throws -> AvailabilityInsert {
        if window.kind == .busy && markedNoTraining {
            return try AvailabilityInsert(
                startsOn: window.startsOn,
                endsOn: window.endsOn,
                sessionsPerWeek: nil,
                maxSessionMin: nil,
                reason: window.reason,
                id: rowID
            )
        }
        return try AvailabilityInsert(confirmed: window, id: rowID)
    }

    /// Why this row cannot be saved as it stands, or nil when it can.
    var problem: String? {
        do {
            _ = try insert()
            return nil
        } catch {
            return ErrorText.message(for: error)
        }
    }
}

struct CalendarGroup: Identifiable, Hashable {
    var id: String { source }
    let source: String
    let calendars: [CalendarInfo]
}

@MainActor
@Observable
final class CalendarPlanModel {
    enum Keys {
        static let calendarIDs = "calendarPlan.calendarIDs"
        static let weeksAhead = "calendarPlan.weeksAhead"
        static let settings = "calendarPlan.proposalSettings"
    }

    static let weeksRange = 1...12
    /// A starting point for the stepper only; the owner's choice is persisted.
    private static let initialWeeksAhead = 4

    private(set) var access: CalendarAccess = .notDetermined
    private(set) var calendars: [CalendarInfo] = []
    var selectedCalendarIDs: Set<String> {
        didSet { defaults.set(selectedCalendarIDs.sorted(), forKey: Keys.calendarIDs) }
    }
    var weeksAhead: Int {
        didSet { defaults.set(weeksAhead, forKey: Keys.weeksAhead) }
    }
    var settings: ProposalSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) {
                defaults.set(data, forKey: Keys.settings)
            }
        }
    }
    var rows: [ProposalRow] = []
    private(set) var existing: [AvailabilityRow] = []
    private(set) var hasSearched = false
    private(set) var isWorking = false
    private(set) var message: String? = nil
    private(set) var offersWebReload = false
    private(set) var savedCount: Int? = nil
    private var searchedRange: ClosedRange<LocalDate>? = nil

    let timeZone: TimeZone
    private let source: any CalendarSource
    private let defaults: UserDefaults
    private let tokenProvider: @MainActor () async throws -> SessionToken
    private let makeREST: @MainActor (String) -> SupabaseREST
    private let now: @Sendable () -> Date
    private let onSaved: @MainActor () -> Void
    private let reloadWeb: @MainActor () -> Void

    init(
        source: any CalendarSource,
        defaults: UserDefaults,
        tokenProvider: @escaping @MainActor () async throws -> SessionToken,
        makeREST: @escaping @MainActor (String) -> SupabaseREST,
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .autoupdatingCurrent,
        onSaved: @escaping @MainActor () -> Void = {},
        reloadWebApp: @escaping @MainActor () -> Void = {}
    ) {
        self.source = source
        self.defaults = defaults
        self.tokenProvider = tokenProvider
        self.makeREST = makeREST
        self.now = now
        self.timeZone = timeZone
        self.onSaved = onSaved
        self.reloadWeb = reloadWebApp

        selectedCalendarIDs = Set(defaults.stringArray(forKey: Keys.calendarIDs) ?? [])
        let storedWeeks = defaults.integer(forKey: Keys.weeksAhead)
        weeksAhead = Self.weeksRange.contains(storedWeeks) ? storedWeeks : Self.initialWeeksAhead
        settings = defaults.data(forKey: Keys.settings)
            .flatMap { try? JSONDecoder().decode(ProposalSettings.self, from: $0) }
            ?? ProposalSettings()
    }

    var calendarGroups: [CalendarGroup] {
        Dictionary(grouping: calendars, by: \.source)
            .map { CalendarGroup(source: $0.key, calendars: $0.value.sorted { $0.title < $1.title }) }
            .sorted { $0.source < $1.source }
    }

    var canSave: Bool {
        let selected = rows.filter(\.isSelected)
        return !isWorking && !selected.isEmpty && selected.allSatisfy { problem(for: $0) == nil }
    }

    /// Why Save is off, when the owner has chosen rows that cannot be saved.
    var saveBlockedReason: String? {
        let blocked = rows.filter { $0.isSelected && problem(for: $0) != nil }.count
        switch blocked {
        case 0: return nil
        case 1: return "Save is off: 1 selected window needs attention. Fix it or leave it unselected."
        default: return "Save is off: \(blocked) selected windows need attention. Fix them or leave them unselected."
        }
    }

    func overlapping(_ row: ProposalRow) -> [AvailabilityRow] {
        existing.filter { $0.id != row.rowID && $0.startsOn <= row.window.endsOn && row.window.startsOn <= $0.endsOn }
    }

    /// Why this row cannot be saved, including overlap with a saved window.
    func problem(for row: ProposalRow) -> String? {
        if !overlapping(row).isEmpty {
            return "Overlaps a window already saved. Change the dates or leave it unselected."
        }
        return row.problem
    }

    func reloadWebApp() {
        offersWebReload = false
        message = nil
        reloadWeb()
    }

    func start() async {
        access = source.accessStatus()
        if access == .granted {
            calendars = await source.calendars()
        }
    }

    func requestAccess() async {
        do {
            _ = try await source.requestAccess()
        } catch {
            message = ErrorText.message(for: error)
        }
        await start()
    }

    func toggleCalendar(_ id: String) {
        if selectedCalendarIDs.contains(id) {
            selectedCalendarIDs.remove(id)
        } else {
            selectedCalendarIDs.insert(id)
        }
    }

    func addKeyword(_ text: String) {
        let keyword = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty,
              !settings.blockingKeywords.contains(where: { $0.caseInsensitiveCompare(keyword) == .orderedSame })
        else { return }
        settings.blockingKeywords.append(keyword)
    }

    func removeKeywords(at offsets: IndexSet) {
        settings.blockingKeywords = settings.blockingKeywords.enumerated()
            .filter { !offsets.contains($0.offset) }
            .map(\.element)
    }

    /// Reads the calendar, proposes windows and loads the windows already saved
    /// over the same dates. A proposal that overlaps one starts unselected; a
    /// busy week starts selected so its missing cap is shown, not overlooked.
    func findWindows() async {
        guard access == .granted else { return }
        isWorking = true
        defer { isWorking = false }
        message = nil
        offersWebReload = false
        savedCount = nil

        let today = LocalDate(now(), timeZone: timeZone)
        let lastDay = today.adding(days: weeksAhead * 7 - 1)
        do {
            let events = await source.events(
                calendarIDs: selectedCalendarIDs,
                from: today.startOfDay(in: timeZone),
                to: lastDay.adding(days: 1).startOfDay(in: timeZone)
            )
            let proposals = CalendarProposals.propose(
                events: events,
                calendarIDs: selectedCalendarIDs,
                today: today,
                weeksAhead: weeksAhead,
                settings: settings,
                timeZone: timeZone
            )
            let token = try await tokenProvider()
            existing = try await makeREST(token.accessToken).availability(overlapping: today...lastDay)
            searchedRange = today...lastDay
            rows = proposals.map { ProposalRow(window: $0, isSelected: true) }
            for index in rows.indices where !overlapping(rows[index]).isEmpty {
                rows[index].isSelected = false
            }
            hasSearched = true
        } catch {
            rows = []
            existing = []
            searchedRange = nil
            show(error)
        }
    }

    /// The only place this screen writes, and only on the owner's Save tap.
    /// Saved windows are read again first, so a window saved meanwhile (on the
    /// web app, or by a second tap) refuses the rows it overlaps.
    func saveSelected() async {
        guard canSave else { return }
        isWorking = true
        defer { isWorking = false }
        message = nil
        offersWebReload = false
        savedCount = nil

        let chosen = rows.filter(\.isSelected)
        do {
            let token = try await tokenProvider()
            let rest = makeREST(token.accessToken)
            existing = try await rest.availability(overlapping: recheckRange(for: chosen))

            let storedIDs = Set(existing.map(\.id))
            let landed = chosen.filter { storedIDs.contains($0.rowID) }
            let unsaved = chosen.filter { !storedIDs.contains($0.rowID) }
            let accepted = unsaved.filter { overlapping($0).isEmpty }
            let refused = unsaved.count - accepted.count
            let inserts = try accepted.map { try $0.insert() }
            let saved = try await rest.insertAvailability(inserts)
            let savedIDs = Set((accepted + landed).map(\.id))
            rows.removeAll { savedIDs.contains($0.id) }
            existing += saved
            if !savedIDs.isEmpty {
                savedCount = savedIDs.count
                onSaved()
            }
            if refused > 0 {
                message = refused == 1
                    ? "1 window was not saved: it overlaps a window saved meanwhile."
                    : "\(refused) windows were not saved: they overlap windows saved meanwhile."
            }
        } catch {
            show(error)
        }
    }

    /// The searched dates plus any a row was edited out to.
    private func recheckRange(for chosen: [ProposalRow]) -> ClosedRange<LocalDate> {
        var lower = chosen.map(\.window.startsOn).min() ?? LocalDate(now(), timeZone: timeZone)
        var upper = chosen.map(\.window.endsOn).max() ?? lower
        if let searchedRange {
            lower = min(lower, searchedRange.lowerBound)
            upper = max(upper, searchedRange.upperBound)
        }
        return lower...max(lower, upper)
    }

    private func show(_ error: any Error) {
        message = ErrorText.message(for: error)
        offersWebReload = ErrorText.offersWebReload(error)
    }
}

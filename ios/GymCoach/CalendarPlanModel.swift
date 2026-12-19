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

    func insert() throws -> AvailabilityInsert {
        if window.kind == .busy && markedNoTraining {
            return try AvailabilityInsert(
                startsOn: window.startsOn,
                endsOn: window.endsOn,
                sessionsPerWeek: nil,
                maxSessionMin: nil,
                reason: window.reason
            )
        }
        return try AvailabilityInsert(confirmed: window)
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
    private(set) var savedCount: Int? = nil

    let timeZone: TimeZone
    private let source: any CalendarSource
    private let defaults: UserDefaults
    private let tokenProvider: @MainActor () async throws -> SessionToken
    private let makeREST: @MainActor (String) -> SupabaseREST
    private let now: @Sendable () -> Date
    private let onSaved: @MainActor () -> Void

    init(
        source: any CalendarSource,
        defaults: UserDefaults,
        tokenProvider: @escaping @MainActor () async throws -> SessionToken,
        makeREST: @escaping @MainActor (String) -> SupabaseREST,
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current,
        onSaved: @escaping @MainActor () -> Void = {}
    ) {
        self.source = source
        self.defaults = defaults
        self.tokenProvider = tokenProvider
        self.makeREST = makeREST
        self.now = now
        self.timeZone = timeZone
        self.onSaved = onSaved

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
        return !isWorking && !selected.isEmpty && selected.allSatisfy { $0.problem == nil }
    }

    func overlapping(_ row: ProposalRow) -> [AvailabilityRow] {
        existing.filter { $0.startsOn <= row.window.endsOn && row.window.startsOn <= $0.endsOn }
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
    /// over the same dates. A proposal that overlaps one starts unselected.
    func findWindows() async {
        guard access == .granted else { return }
        isWorking = true
        defer { isWorking = false }
        message = nil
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
            rows = proposals.map { ProposalRow(window: $0, isSelected: $0.kind == .noTraining) }
            for index in rows.indices where !overlapping(rows[index]).isEmpty {
                rows[index].isSelected = false
            }
            hasSearched = true
        } catch {
            rows = []
            existing = []
            message = ErrorText.message(for: error)
        }
    }

    /// The only place this screen writes, and only on the owner's Save tap.
    func saveSelected() async {
        guard canSave else { return }
        isWorking = true
        defer { isWorking = false }
        message = nil

        let chosen = rows.filter(\.isSelected)
        do {
            let inserts = try chosen.map { try $0.insert() }
            let token = try await tokenProvider()
            let saved = try await makeREST(token.accessToken).insertAvailability(inserts)
            let savedIDs = Set(chosen.map(\.id))
            rows.removeAll { savedIDs.contains($0.id) }
            existing += saved
            savedCount = inserts.count
            onSaved()
        } catch {
            message = ErrorText.message(for: error)
        }
    }
}

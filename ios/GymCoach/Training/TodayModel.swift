import Foundation
import GymCoachCore
import Observation

enum TodayEmpty: Equatable {
    case noRules
    case noBlock
    case noDays
    case noExercises(dayName: String)

    var title: String {
        switch self {
        case .noRules: "No rules yet"
        case .noBlock: "No active block"
        case .noDays: "The block has no days"
        case .noExercises(let name): "\(name) has no exercises"
        }
    }

    var message: String {
        switch self {
        case .noRules: "Targets come from your rules document. Add one in Settings and today's plan appears here."
        case .noBlock: "Plan a block and today's session appears here with exact targets."
        case .noDays: "Add training days to the active block in Block."
        case .noExercises: "Add exercises to this day in Block."
        }
    }

    var actionTitle: String {
        switch self {
        case .noRules: "Open Settings"
        case .noBlock, .noDays, .noExercises: "Open Block"
        }
    }

    var section: WebSection {
        switch self {
        case .noRules: .settings
        case .noBlock, .noDays, .noExercises: .block
        }
    }
}

struct TodayBanner: Identifiable, Equatable {
    enum Action: Equatable {
        case finish(sessionID: String)
        case openWeb(WebSection)
    }

    let id: String
    let kind: StatusBanner.Kind
    let title: String
    let message: String?
    var actionTitle: String?
    var action: Action?
}

struct VolumeSummary: Equatable {
    let onTarget: Int
    let total: Int
}

struct TodayPlan: Equatable {
    let day: CoachEngine.Day
    let plan: CoachEngine.DayPlan
    let volume: VolumeSummary?

    var name: String {
        plan.dayName ?? day.name ?? "Today"
    }

    var exercises: [CoachEngine.Target] {
        plan.exercises
    }

    var setCount: Int {
        exercises.reduce(0) { $0 + ($1.sets ?? 0) }
    }
}

enum TodayContent: Equatable {
    case loading
    case failed(String, offersWebReload: Bool)
    case empty(TodayEmpty)
    case plan(TodayPlan)
}

struct TodayState: Equatable {
    var content: TodayContent
    var banners: [TodayBanner] = []
    /// Today's session when one was started and not finished.
    var openSession: SessionRecord?
}

/// What Today shows, worked out from the loaded rows. Every number in it comes
/// from the engine with the rules document.
enum TodayPlanner {
    static func state(data: TrainingData, engine: CoachEngine, today: LocalDate, now: Date, timeZone: TimeZone) -> TodayState {
        var state = TodayState(content: .loading)
        state.openSession = data.sessions.first { $0.date == today && $0.isOpen }

        var banners: [TodayBanner] = []
        if let unfinished = unfinishedSession(data.sessions, today: today) {
            banners.append(TodayBanner(
                id: "unfinished",
                kind: .warn,
                title: "Unfinished workout",
                message: "The session from \(display(unfinished.date, timeZone)) was never finished, so its sets do not count toward your next targets yet.",
                actionTitle: "Finish it",
                action: .finish(sessionID: unfinished.id)
            ))
        }
        if let rules = data.rules {
            let reasons = deloadReasons(data: data, rules: rules, engine: engine, today: today, now: now)
            if !reasons.isEmpty {
                banners.append(TodayBanner(
                    id: "deload",
                    kind: .warn,
                    title: "Deload due",
                    message: reasons.map(\.text).joined(separator: "\n"),
                    actionTitle: "Ask the coach",
                    action: .openWeb(.today)
                ))
            }
            if let due = checkinDue(data: data, rules: rules, engine: engine, today: today) {
                banners.append(TodayBanner(
                    id: "checkin",
                    kind: .warn,
                    title: "Check-in due",
                    message: "\(due.days) days since \(display(due.since, timeZone)). The coach reviews what you logged against the block and says what to change.",
                    actionTitle: "Run a check-in",
                    action: .openWeb(.today)
                ))
            }
        }
        if let window = restWindow(data.availability, today: today) {
            let reason = window.reason.isEmpty ? nil : window.reason
            banners.append(TodayBanner(id: "rest", kind: .warn, title: "Rest window until \(display(window.endsOn, timeZone))", message: reason))
        }
        state.banners = banners

        guard let rules = data.rules else {
            state.content = .empty(.noRules)
            return state
        }
        guard data.activeBlock != nil else {
            state.content = .empty(.noBlock)
            return state
        }
        guard let day = dayForToday(data, engine: engine) else {
            state.content = .empty(.noDays)
            return state
        }

        let plan: CoachEngine.DayPlan
        do {
            plan = try engine.plan(day: day, slots: data.slots, exercises: data.exercises, states: data.liftState, rules: rules)
        } catch {
            state.content = .failed(ErrorText.message(for: error), offersWebReload: false)
            return state
        }

        if let reason = plan.reason {
            state.banners.append(TodayBanner(id: "reason", kind: .bad, title: "Cannot plan this day", message: reason))
        }
        for (index, flag) in plan.flags.enumerated() {
            state.banners.append(TodayBanner(id: "flag-\(index)", kind: .warn, title: flag.exercise ?? "Flagged", message: flag.flag))
        }
        if plan.exercises.isEmpty {
            state.content = .empty(.noExercises(dayName: plan.dayName ?? day.name ?? "This day"))
            return state
        }
        state.content = .plan(TodayPlan(day: day, plan: plan, volume: volume(data, rules: rules, engine: engine, today: today)))
        return state
    }

    static func dayForToday(_ data: TrainingData, engine: CoachEngine) -> CoachEngine.Day? {
        guard !data.days.isEmpty else { return nil }
        let fallback = try? engine.nextDayIndex(lastCompleteIndex: nil, dayCount: data.days.count)
        guard let index = data.rotation?.dayIndex ?? fallback else { return nil }
        return data.days.first { $0.dayIndex == index } ?? data.days.first
    }

    /// `unfinishedSession` in screens-today.js.
    static func unfinishedSession(_ sessions: [SessionRecord], today: LocalDate) -> SessionRecord? {
        sessions
            .filter { $0.kind == "training" && $0.status == "planned" && $0.date < today }
            .max { $0.date < $1.date }
    }

    static func restWindow(_ windows: [AvailabilityRow], today: LocalDate) -> AvailabilityRow? {
        windows
            .filter { $0.sessionsPerWeek == nil && $0.startsOn <= today && today <= $0.endsOn }
            .max { $0.endsOn < $1.endsOn }
    }

    /// `deloadReasons` in screens-today.js.
    static func deloadReasons(data: TrainingData, rules: JSONValue, engine: CoachEngine, today: LocalDate, now: Date) -> [CoachEngine.DeloadReason] {
        if let name = data.activeBlock?.name, name.range(of: "deload", options: .caseInsensitive) != nil { return [] }
        // created_at is rewritten without fractional seconds, which JavaScriptCore's Date.parse may refuse.
        let jobs = data.jobs.map { job in
            CoachEngine.Job(
                kind: job.kind,
                status: job.status,
                createdAt: Timestamp.parse(job.createdAt).map { ISO8601DateFormatter().string(from: $0) },
                finishedAt: job.finishedAt,
                instructions: job.instructions
            )
        }
        if (try? engine.deloadAsked(jobs: jobs, now: now)) == true { return [] }
        let sessions = data.sessions.map { CoachEngine.Session(date: $0.date, kind: $0.kind, status: $0.status, effort: $0.effort) }
        let status = try? engine.deloadDue(liftState: data.liftState, sessions: sessions, activeBlock: block(data), rules: rules, today: today)
        return status?.reasons ?? []
    }

    static func checkinDue(data: TrainingData, rules: JSONValue, engine: CoachEngine, today: LocalDate) -> CoachEngine.CheckinReminder? {
        let jobs = data.jobs.map { CoachEngine.Job(kind: $0.kind, status: $0.status, createdAt: $0.createdAt, finishedAt: $0.finishedAt) }
        return try? engine.checkinDue(jobs: jobs, activeBlock: block(data), rules: rules, today: today)
    }

    static func volume(_ data: TrainingData, rules: JSONValue, engine: CoachEngine, today: LocalDate) -> VolumeSummary? {
        let week = data.weeklyVolume.filter { $0.weekStart == today.isoWeekStart }
        guard let rows = try? engine.volumeVsTarget(weeklyVolume: week, rules: rules) else { return nil }
        let targeted = rows.filter { $0.target != nil }
        guard !targeted.isEmpty else { return nil }
        return VolumeSummary(onTarget: targeted.filter { ($0.shortBy ?? 0) <= 0 }.count, total: targeted.count)
    }

    private static func block(_ data: TrainingData) -> CoachEngine.Block? {
        data.activeBlock.map { CoachEngine.Block(id: $0.id, startsOn: $0.startsOn, createdAt: $0.createdAt) }
    }

    static func display(_ date: LocalDate, _ timeZone: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.timeZone = timeZone
        return date.startOfDay(in: timeZone).formatted(style)
    }
}

@MainActor
@Observable
final class TodayModel {
    let store: TrainingStore
    private(set) var isStarting = false
    /// Bumped each time a session starts, for the haptic and the morph.
    private(set) var startCount = 0
    private(set) var startProblem: String?
    @ObservationIgnored private var cache: (key: String, state: TodayState)?

    init(store: TrainingStore) {
        self.store = store
    }

    var state: TodayState {
        guard let engine = store.engine else {
            return TodayState(content: .failed(store.engineProblem ?? "", offersWebReload: false))
        }
        guard let data = store.data else {
            if case .failed(let message) = store.phase {
                return TodayState(content: .failed(message, offersWebReload: store.offersWebReload))
            }
            return TodayState(content: .loading)
        }
        let now = store.now()
        let timeZone = store.timeZone
        let today = LocalDate(now, timeZone: timeZone)
        let key = "\(store.revision)|\(today)|\(timeZone.identifier)|\(timeZone.secondsFromGMT(for: now))"
        if let cache, cache.key == key { return cache.state }
        let fresh = TodayPlanner.state(data: data, engine: engine, today: today, now: now, timeZone: timeZone)
        cache = (key, fresh)
        return fresh
    }

    /// The session pill's label before a session: "Start Push A", or "Resume"
    /// when today's session is already open.
    var startTitle: String? {
        let state = self.state
        guard case .plan(let plan) = state.content else { return nil }
        return state.openSession == nil ? "Start \(plan.name)" : "Resume \(plan.name)"
    }

    /// Writes the session and one frozen target per exercise, as `startSession`
    /// in screens-today.js does, and opens it for logging. Returns its id.
    @discardableResult
    func start() async -> String? {
        let state = self.state
        if let open = state.openSession {
            await store.open(open.id)
            return open.id
        }
        guard !isStarting, case .plan(let plan) = state.content, let block = store.data?.activeBlock else { return nil }
        isStarting = true
        defer { isStarting = false }
        startProblem = nil

        let sessionID = store.newID()
        let queuedAt = store.now()
        let session: PendingWrite
        let exercises: PendingWrite
        do {
            session = try .insert(
                into: "sessions",
                [SessionInsert(id: sessionID, date: store.today, blockID: block.id, dayIndex: plan.day.dayIndex)],
                queuedAt: queuedAt,
                groupID: sessionID,
                blocksGroup: true
            )
            let rows = plan.exercises.enumerated().compactMap { index, target -> SessionExerciseInsert? in
                guard let exerciseID = target.exerciseId else { return nil }
                return SessionExerciseInsert(
                    id: store.newID(),
                    sessionID: sessionID,
                    slotID: target.slotId,
                    exerciseID: exerciseID,
                    position: index,
                    targetWeight: target.weight,
                    targetUnit: target.unit,
                    targetReps: target.reps,
                    targetSets: target.sets
                )
            }
            exercises = try .insert(
                into: "session_exercises",
                rows,
                queuedAt: queuedAt,
                groupID: sessionID,
                blocksGroup: true
            )
            try await store.enqueue([session, exercises])
        } catch {
            startProblem = ErrorText.message(for: error)
            return nil
        }

        store.apply(session)
        guard let record = store.data?.sessions.first(where: { $0.id == sessionID }) else { return nil }
        var detail = SessionDetail(session: record)
        detail.apply(exercises)
        store.begin(detail)
        startCount += 1
        store.flushSoon()
        return sessionID
    }
}

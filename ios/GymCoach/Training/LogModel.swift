import Foundation
import GymCoachCore
import Observation

struct LogSet: Identifiable, Equatable {
    let number: Int
    let draft: SetDraft
    let status: SetRow.Status

    var id: Int { number }
}

struct LogExercise: Identifiable, Equatable {
    let id: String
    let name: String
    let perHand: Bool
    let unit: WeightUnit
    let target: SetDraft
    let targetSets: Int
    /// The load step in `unit`, or nil when the rules give none.
    let loadStep: Double?
    let restSeconds: Int?
    let notes: String?
    let sets: [LogSet]
    let loggedCount: Int
    let isSkipped: Bool

    var isFinished: Bool {
        isSkipped || (targetSets > 0 && loggedCount >= targetSets)
    }
}

struct RestState: Equatable {
    let endsAt: Date
    let seconds: Int
    let exerciseName: String
}

/// "Next time 26 × 8 ↑": the target `nextTarget` gives once this session counts.
struct NextTimeNote: Equatable {
    enum Direction: Equatable {
        case up
        case down
    }

    let weight: Double?
    let unit: WeightUnit
    let reps: Int?
    let sets: Int?
    let perHand: Bool
    let label: String?
    let direction: Direction?

    init(target: CoachEngine.Target, comparedWith last: Double?) {
        weight = target.weight
        unit = target.unit
        reps = target.reps
        sets = target.sets
        perHand = target.perHand
        label = target.label
        if let weight = target.weight, let last, weight != last {
            direction = weight > last ? .up : .down
        } else {
            direction = nil
        }
    }
}

struct UndoAction: Identifiable, Equatable {
    let id: UUID
    let message: String
    let write: PendingWrite
    let revert: PendingWrite
    let sessionExerciseID: String
    let startedRest: Bool
}

enum LogContent: Equatable {
    case loading
    case unavailable(String)
    case noSession
    case empty(String?)
    case exercises([LogExercise])
}

struct SessionPill: Equatable {
    let title: String
    let restEndsAt: Date?
}

/// The Finish sheet's fields as text, prefilled from the Watch workout when
/// there is one. Saved with the shape `save-finish` in screens-workout.js writes.
struct FinishForm: Identifiable, Equatable {
    enum Source: Equatable {
        case none
        case health
        case clock
    }

    let id: String
    var durationMin = ""
    var effort = ""
    var activeCalories = ""
    var totalCalories = ""
    var avgHR = ""
    var peakHR = ""
    var zones = ""
    var pain = "none"
    var notes = ""
    var source = Source.none
    /// Candidate Watch workouts when auto-matching is ambiguous; the lifter picks one.
    var healthCandidates: [StrengthWorkout] = []

    init(session: SessionRecord) {
        id = session.id
        durationMin = Self.text(session.durationMin)
        effort = Self.text(session.effort)
        activeCalories = Self.text(session.calories)
        totalCalories = Self.text(session.totalCalories)
        avgHR = Self.text(session.avgHR)
        peakHR = Self.text(session.peakHR)
        if case .string(let raw)? = session.hrZones?["raw"] { zones = raw }
        pain = session.pain ?? "none"
        notes = session.notes ?? ""
    }

    mutating func fill(from summary: WorkoutSummary) {
        func put(_ value: Double?, in field: inout String) {
            if let n = WorkoutPrefill.rounded(value) { field = String(n) }
        }
        put(summary.durationMin, in: &durationMin)
        put(summary.activeCalories, in: &activeCalories)
        put(summary.totalCalories, in: &totalCalories)
        put(summary.avgHR, in: &avgHR)
        put(summary.peakHR, in: &peakHR)
        put(summary.effort1to10, in: &effort)
        if let text = WorkoutPrefill.zonesText(summary.zoneMinutes) { zones = text }
        source = .health
        healthCandidates = []
    }

    mutating func selectCandidate(_ workout: StrengthWorkout) {
        fill(from: workout.summary)
    }

    /// What the database checks would reject, in words.
    var problem: String? {
        let wholeNumbers = [("Duration", durationMin), ("Active calories", activeCalories), ("Total calories", totalCalories),
                            ("Average heart rate", avgHR), ("Peak heart rate", peakHR), ("Effort", effort)]
        for (name, text) in wholeNumbers where !text.trimmed.isEmpty && Int(text.trimmed) == nil {
            return "\(name) must be a whole number."
        }
        for (name, text) in wholeNumbers.prefix(3) where (Int(text.trimmed) ?? 0) < 0 {
            return "\(name) cannot be negative."
        }
        for (name, text) in [("Average heart rate", avgHR), ("Peak heart rate", peakHR)] where (Int(text.trimmed) ?? 1) <= 0 {
            return "\(name) must be above zero."
        }
        if let value = Int(effort.trimmed), !(1...10).contains(value) {
            return "Effort is from 1 to 10."
        }
        if pain.trimmed.isEmpty {
            return "Pain is required. Write none if there was none."
        }
        return nil
    }

    func finish(status: String, existingZones: JSONValue?) -> SessionFinish {
        SessionFinish(
            status: status,
            durationMin: Int(durationMin.trimmed),
            calories: Int(activeCalories.trimmed),
            totalCalories: Int(totalCalories.trimmed),
            avgHR: Int(avgHR.trimmed),
            peakHR: Int(peakHR.trimmed),
            effort: Int(effort.trimmed),
            hrZones: SessionFinish.hrZones(text: zones, existing: existingZones),
            pain: pain.trimmed,
            notes: notes.trimmed.isEmpty ? nil : notes.trimmed
        )
    }

    private static func text(_ value: Int?) -> String {
        value.map(String.init) ?? ""
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

@MainActor
@Observable
final class LogModel {
    let store: TrainingStore
    var selectedExerciseID: String?
    var finishForm: FinishForm?
    private(set) var finishProblem: String?
    private(set) var rest: RestState?
    private(set) var undo: UndoAction?
    private(set) var nextTimes: [String: NextTimeNote] = [:]
    private(set) var problem: String?
    private(set) var restFinishedCount = 0
    private(set) var exercisesDoneCount = 0
    private(set) var undoCount = 0

    private static let lateRestFeedbackWindow: TimeInterval = 15

    private let alerts: any RestAlerts
    private let health: (any HealthSource)?
    private let liveActivity: any RestLiveActivityControlling
    private let watchWorkout: (LocalDate) -> WorkoutSummary?
    @ObservationIgnored private var restTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightSetKeys: Set<String> = []
    @ObservationIgnored private var cache: (revision: Int, exercises: [LogExercise])?

    init(
        store: TrainingStore,
        alerts: any RestAlerts,
        health: (any HealthSource)?,
        liveActivity: any RestLiveActivityControlling = NoopRestLiveActivityController(),
        watchWorkout: @escaping (LocalDate) -> WorkoutSummary? = { _ in nil }
    ) {
        self.store = store
        self.alerts = alerts
        self.health = health
        self.liveActivity = liveActivity
        self.watchWorkout = watchWorkout
    }

    var isSessionOpen: Bool {
        store.detail?.session.isOpen == true
    }

    var content: LogContent {
        if let problem = store.engineProblem { return .unavailable(problem) }
        guard let detail = store.detail else {
            if store.data == nil {
                if case .failed(let message) = store.phase { return .unavailable(message) }
                return .loading
            }
            return .noSession
        }
        if detail.exercises.isEmpty { return .empty(store.detailMessage) }
        return .exercises(exercises)
    }

    var exercises: [LogExercise] {
        guard let detail = store.detail, let engine = store.engine else { return [] }
        if let cache, cache.revision == store.revision { return cache.exercises }
        let data = store.data ?? TrainingData()
        let built = detail.exercises.map { Self.build($0, detail: detail, data: data, engine: engine) }
        cache = (store.revision, built)
        return built
    }

    /// The exercise being logged: the one picked, else the first not finished.
    var focused: LogExercise? {
        let list = exercises
        if let selectedExerciseID, let picked = list.first(where: { $0.id == selectedExerciseID }) { return picked }
        return list.first { !$0.isFinished }
    }

    var allFinished: Bool {
        let list = exercises
        return !list.isEmpty && list.allSatisfy(\.isFinished)
    }

    var pill: SessionPill? {
        guard let detail = store.detail, detail.session.isOpen else { return nil }
        if let rest { return SessionPill(title: rest.exerciseName, restEndsAt: rest.endsAt) }
        if let focused {
            let next = min(focused.loggedCount + 1, max(focused.targetSets, 1))
            return SessionPill(title: "\(focused.name) · set \(next) of \(focused.targetSets)", restEndsAt: nil)
        }
        return SessionPill(title: "Finish session", restEndsAt: nil)
    }

    /// Opens today's session when Log is shown without one.
    func appear() async {
        if store.data == nil { await store.load() }
        syncRest()
        guard store.detail == nil,
              let open = store.data?.sessions.first(where: { $0.date == store.today && $0.isOpen }) else { return }
        await store.open(open.id)
    }

    func open(_ sessionID: String, finishing: Bool) async {
        await store.open(sessionID)
        if finishing { await beginFinish() }
    }

    /// One set, logged at whatever the row shows. A set already logged is
    /// corrected in place, as Edit sets does on the web.
    func log(_ draft: SetDraft, setNumber: Int, in sessionExerciseID: String) async {
        guard let detail = store.detail else { return }
        guard detail.session.isOpen else {
            problem = "This session is already finished."
            return
        }
        guard let row = detail.exercises.first(where: { $0.id == sessionExerciseID }),
              let before = exercises.first(where: { $0.id == sessionExerciseID }) else { return }
        let key = "\(sessionExerciseID)|\(setNumber)"
        guard !inFlightSetKeys.contains(key) else { return }
        inFlightSetKeys.insert(key)
        defer { inFlightSetKeys.remove(key) }

        problem = nil
        let existing = detail.sets(of: row.id).first { $0.setNo == setNumber }
        let queuedAt = store.now()
        let ownerUserID = store.currentUserID
        let write: PendingWrite
        var revert: PendingWrite
        do {
            let draftWrite: PendingWrite
            if let existing {
                draftWrite = try .update(
                    "sets",
                    id: existing.id,
                    SetUpdate(weight: draft.load, unit: before.unit, reps: draft.reps, partial: draft.partial),
                    queuedAt: queuedAt,
                    ownerUserID: ownerUserID,
                    groupID: detail.session.id
                )
                revert = try .update(
                    "sets",
                    id: existing.id,
                    SetUpdate(restoring: existing),
                    queuedAt: queuedAt,
                    ownerUserID: ownerUserID,
                    groupID: detail.session.id
                )
            } else {
                let insert = SetInsert(
                    id: store.newID(),
                    sessionExerciseID: row.id,
                    setNo: setNumber,
                    weight: draft.load,
                    unit: before.unit,
                    reps: draft.reps,
                    partial: draft.partial
                )
                draftWrite = try .insert(
                    into: "sets",
                    [insert],
                    queuedAt: queuedAt,
                    ownerUserID: ownerUserID,
                    groupID: detail.session.id
                )
                revert = .delete(
                    from: "sets",
                    id: insert.id,
                    queuedAt: queuedAt,
                    ownerUserID: ownerUserID,
                    groupID: detail.session.id,
                    blocksGroup: true
                )
            }
            write = try await store.enqueue(draftWrite)
            if revert.ownerUserID == nil { revert.ownerUserID = write.ownerUserID }
        } catch {
            problem = ErrorText.message(for: error)
            return
        }

        store.apply(write)
        let after = exercises.first { $0.id == sessionExerciseID }
        if let after, after.isFinished {
            nextTimes[row.id] = nextTime(for: row.id)
            if !before.isFinished {
                exercisesDoneCount += 1
                if selectedExerciseID == row.id { selectedExerciseID = nil }
            }
        }

        var startedRest = false
        if allFinished {
            if rest != nil { skipRest() }
        } else if existing == nil, let seconds = after?.restSeconds {
            startRest(seconds: seconds, after: before.name)
            startedRest = true
        } else if existing == nil, rest != nil {
            skipRest()
        }
        let message = existing == nil ? "Set \(setNumber) logged" : "Set \(setNumber) changed"
        undo = UndoAction(id: write.qid, message: message, write: write, revert: revert,
                          sessionExerciseID: row.id, startedRest: startedRest)
        store.flushSoon()
    }

    /// Marks an exercise as skipped (`deviation_note = "skipped"`) and deletes
    /// any sets already logged for it, matching `skip-exercise` on the web.
    func skipExercise(_ sessionExerciseID: String) async {
        guard let detail = store.detail, detail.session.isOpen,
              let row = detail.exercises.first(where: { $0.id == sessionExerciseID }),
              !row.isSkipped else { return }
        problem = nil
        let queuedAt = store.now()
        var writes: [PendingWrite] = detail.sets(of: row.id).map { set in
            .delete(
                from: "sets",
                id: set.id,
                queuedAt: queuedAt,
                groupID: detail.session.id,
                blocksGroup: true
            )
        }
        do {
            let skipWrite = try PendingWrite.update(
                "session_exercises",
                id: row.id,
                SessionExerciseDeviation(deviationNote: SessionExerciseRecord.skippedNote),
                queuedAt: queuedAt,
                groupID: detail.session.id
            )
            writes.append(skipWrite)
            try await store.enqueue(writes)
        } catch {
            problem = ErrorText.message(for: error)
            return
        }
        for write in writes { store.apply(write) }
        nextTimes[row.id] = nil
        if selectedExerciseID == row.id { selectedExerciseID = nil }
        if allFinished, rest != nil { skipRest() }
        undo = nil
        store.flushSoon()
    }

    /// Clears `deviation_note` on a skipped exercise, matching `unskip-exercise` on the web.
    func unskipExercise(_ sessionExerciseID: String) async {
        guard let detail = store.detail, detail.session.isOpen,
              let row = detail.exercises.first(where: { $0.id == sessionExerciseID }),
              row.isSkipped else { return }
        problem = nil
        let write: PendingWrite
        do {
            write = try .update(
                "session_exercises",
                id: row.id,
                SessionExerciseDeviation(deviationNote: nil),
                queuedAt: store.now(),
                groupID: detail.session.id
            )
            try await store.enqueue(write)
        } catch {
            problem = ErrorText.message(for: error)
            return
        }
        store.apply(write)
        selectedExerciseID = row.id
        store.flushSoon()
    }

    /// Takes the last log back. Unsent, it never leaves the phone; sent, a
    /// compensating write goes through the outbox after it.
    func undoLast() async {
        guard let undo else { return }
        guard let detail = store.detail, detail.session.isOpen else {
            self.undo = nil
            problem = "This session is already finished."
            return
        }
        let withdrawn = await store.withdraw(undo.write)
        if !withdrawn {
            do {
                try await store.enqueue(undo.revert)
            } catch {
                problem = ErrorText.message(for: error)
                return
            }
        }
        self.undo = nil
        undoCount += 1
        store.apply(undo.revert)
        if undo.startedRest { skipRest() }
        if let exercise = exercises.first(where: { $0.id == undo.sessionExerciseID }), exercise.isFinished {
            nextTimes[undo.sessionExerciseID] = nextTime(for: undo.sessionExerciseID)
        } else {
            nextTimes[undo.sessionExerciseID] = nil
        }
        if !withdrawn { store.flushSoon() }
    }

    func dismissUndo(_ id: UUID) {
        if undo?.id == id { undo = nil }
    }

    func skipRest() {
        restTask?.cancel()
        restTask = nil
        rest = nil
        alerts.restCancelled()
        liveActivity.end()
    }

    /// Reconciles the running rest timer against `endsAt`, e.g. when returning
    /// from the Lock Screen or when the in-app clock reaches zero.
    func syncRest() {
        guard let rest else { return }
        let remaining = rest.endsAt.timeIntervalSince(store.now())
        if remaining <= 0 {
            restEnded(endedAt: rest.endsAt)
        } else {
            scheduleRestTask(for: rest.endsAt)
        }
    }

    private func startRest(seconds: Int, after name: String) {
        restTask?.cancel()
        let endsAt = store.now().addingTimeInterval(TimeInterval(seconds))
        let state = RestState(endsAt: endsAt, seconds: seconds, exerciseName: name)
        rest = state
        let next = focused
        alerts.restStarted(endsAt: endsAt, title: "Rest over", body: next.map { "Next: \($0.name)" } ?? name)
        if let sessionID = store.detail?.session.id,
           let contentState = RestLiveActivityState.derive(rest: state, focused: next) {
            liveActivity.startOrUpdate(sessionID: sessionID, state: contentState)
        }
        scheduleRestTask(for: endsAt)
    }

    private func scheduleRestTask(for endsAt: Date) {
        restTask?.cancel()
        let remaining = max(0, endsAt.timeIntervalSince(store.now()))
        restTask = Task { [weak self] in
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled else { return }
            self?.syncRest()
        }
    }

    private func restEnded(endedAt: Date) {
        rest = nil
        restTask = nil
        if store.now().timeIntervalSince(endedAt) < Self.lateRestFeedbackWindow {
            restFinishedCount += 1
        }
        alerts.restCancelled()
        liveActivity.end()
    }

    private func nextTime(for sessionExerciseID: String) -> NextTimeNote? {
        guard let engine = store.engine, let data = store.data, let rules = data.rules, let detail = store.detail,
              let row = detail.exercises.first(where: { $0.id == sessionExerciseID }),
              let slot = data.slot(row.slotID), let exercise = data.exercise(row.exerciseID) else { return nil }
        let previous = data.liftState.first { $0.exerciseId == exercise.id }
        let sets = detail.exercises
            .filter { $0.exerciseID == exercise.id }
            .flatMap { detail.sets(of: $0.id) }
        guard let state = LiftStateProjection.after(sets: sets, date: detail.session.date, exerciseID: exercise.id,
                                                    previous: previous, repMin: slot.repMin),
              let target = try? engine.nextTarget(slot: slot, exercise: exercise, state: state, similar: data.liftState, rules: rules)
        else { return nil }
        return NextTimeNote(target: target, comparedWith: state.lastWeight)
    }

    func beginFinish() async {
        guard let detail = store.detail, detail.session.isOpen else { return }
        finishProblem = nil
        var form = FinishForm(session: detail.session)
        if let health, health.isAvailable {
            do {
                try await health.requestAuthorization()
                let dayStart = detail.session.date.startOfDay(in: store.timeZone)
                let dayEnd = detail.session.date.adding(days: 1).startOfDay(in: store.timeZone).addingTimeInterval(3 * 3600)
                let workouts = try await health.strengthWorkouts(from: dayStart, to: dayEnd)
                switch WorkoutMatch.match(session: detail.session, workouts: workouts, now: store.now(), timeZone: store.timeZone) {
                case .matched(let workout):
                    form.fill(from: workout.summary)
                case .ambiguous(let candidates):
                    form.healthCandidates = candidates
                case .none:
                    break
                }
            } catch {
                form.source = .none
            }
        }
        if form.source == .none, form.healthCandidates.isEmpty, let summary = watchWorkout(detail.session.date) {
            form.fill(from: summary)
        }
        if form.durationMin.isEmpty, let created = Timestamp.parse(detail.session.createdAt) {
            let minutes = Int((store.now().timeIntervalSince(created) / 60).rounded())
            if (1...240).contains(minutes) {
                form.durationMin = String(minutes)
                if form.source == .none { form.source = .clock }
            }
        }
        finishForm = form
    }

    /// Saves the Finish sheet: the status the logged sets earn, the session's
    /// numbers, and the rotation moved on. True when the sheet can close.
    @discardableResult
    func finish(_ form: FinishForm) async -> Bool {
        guard let detail = store.detail, detail.session.id == form.id, detail.session.isOpen,
              let engine = store.engine else { return false }
        if let problem = form.problem {
            finishProblem = problem
            return false
        }
        let write: PendingWrite
        let status: String
        do {
            status = try SessionOutcome.status(of: detail, slots: store.data?.slots ?? [], rules: store.data?.rules, engine: engine)
            write = try .update(
                "sessions",
                id: detail.session.id,
                form.finish(status: status, existingZones: detail.session.hrZones),
                queuedAt: store.now(),
                groupID: detail.session.id,
                waitsForGroup: true
            )
            try await store.enqueue(write)
        } catch {
            finishProblem = ErrorText.message(for: error)
            return false
        }

        store.apply(write)
        if let session = store.data?.sessions.first(where: { $0.id == detail.session.id }) {
            store.advanceRotation(after: session, status: status)
        }
        skipRest()
        undo = nil
        nextTimes = [:]
        selectedExerciseID = nil
        finishForm = nil
        finishProblem = nil
        store.close()
        store.flushSoon(thenReload: true)
        return true
    }

    private static func build(_ row: SessionExerciseRecord, detail: SessionDetail, data: TrainingData, engine: CoachEngine) -> LogExercise {
        let exercise = data.exercise(row.exerciseID)
        let slot = data.slot(row.slotID)
        let rules = data.rules ?? .null
        let increment = exercise.flatMap { try? engine.increment(for: $0, rules: rules) }
        let unit = row.targetUnit ?? rulesUnit(rules) ?? increment?.unit ?? .lb
        let loadStep = increment.flatMap { try? engine.toUnit($0.value, from: $0.unit, to: unit) }
        let rest = exercise.flatMap { try? engine.rest(for: slot, exercise: $0, rules: rules) } ?? slot?.restS

        let logged = detail.sets(of: row.id).filter(\.done)
        let count = max(row.targetSets ?? 0, logged.map(\.setNo).max() ?? 0)
        let target = SetDraft(load: row.targetWeight, reps: row.targetReps ?? 0)
        let next = count > 0 ? (1...count).first { number in !logged.contains { $0.setNo == number } } : nil
        let sets: [LogSet] = count > 0 ? (1...count).map { number in
            if let set = logged.first(where: { $0.setNo == number }) {
                return LogSet(number: number, draft: SetDraft(load: set.weight, reps: set.reps ?? 0, partial: set.partial), status: .logged)
            }
            return LogSet(number: number, draft: target, status: number == next ? .next : .upcoming)
        } : []

        return LogExercise(
            id: row.id,
            name: exercise?.name ?? "Unknown exercise",
            perHand: exercise?.loadMode == .perHand,
            unit: unit,
            target: target,
            targetSets: row.targetSets ?? 0,
            loadStep: loadStep.flatMap { $0 > 0 ? $0 : nil },
            restSeconds: rest.flatMap { $0 > 0 ? $0 : nil },
            notes: slot?.notes,
            sets: sets,
            loggedCount: logged.count,
            isSkipped: row.isSkipped
        )
    }

    private static func rulesUnit(_ rules: JSONValue) -> WeightUnit? {
        guard case .string(let raw)? = rules["units"]?["weight"] else { return nil }
        return WeightUnit(rawValue: raw)
    }
}

import Foundation
import GymCoachCore
import Observation
import WatchConnectivity

/// Builds the Watch's `PlanSummary` strictly from loaded database rows and
/// `CoachEngine` output. Never invents coaching text or defaults.
enum WatchPlanBuilder {
    static func build(
        data: TrainingData,
        state: TodayState,
        today: LocalDate,
        timeZone: TimeZone,
        engine: CoachEngine? = nil
    ) -> PlanSummary? {
        guard case .plan(let todayPlan) = state.content else { return nil }
        let rules = data.rules ?? .null

        let sessionWarnings = collectSessionWarnings(data: data, banners: state.banners, timeZone: timeZone)

        let slots: [PlanSlot] = todayPlan.exercises.enumerated().map { index, target in
            let exercise = target.exerciseId.flatMap { data.exercise($0) }
            let slot = data.slot(target.slotId)
            let slotNotes = trimmed(target.notes ?? slot?.notes)
            let exerciseCues = trimmed(exercise?.cues)

            let doCues = deduplicated([exerciseCues, slotNotes])

            let flag = trimmed(target.flag ?? exercise?.flag)
            // In engine.js, `label` is the opener label when `lastLogged == nil`,
            // and a stall intervention or back-off label only when `lastLogged != nil`.
            let stallOrBackoff = target.lastLogged != nil ? trimmed(target.label) : nil
            let dontCues = deduplicated([flag, stallOrBackoff])

            let weight = target.weight
            let loadStep: Double? = {
                guard weight != nil, let engine, let exercise,
                      let increment = try? engine.increment(for: exercise, rules: rules),
                      let step = try? engine.toUnit(increment.value, from: increment.unit, to: target.unit),
                      step > 0 else { return nil }
                return step
            }()
            return PlanSlot(
                position: slot?.position ?? index,
                exerciseName: target.name ?? exercise?.name ?? "Unknown exercise",
                sets: target.sets ?? slot?.sets ?? 0,
                repMin: slot?.repMin ?? target.reps ?? 0,
                repMax: slot?.repMax ?? target.reps ?? 0,
                restSeconds: target.restS ?? slot?.restS,
                notes: slotNotes,
                targetLoad: weight,
                targetUnit: weight == nil ? nil : target.unit,
                slotID: target.slotId,
                exerciseID: target.exerciseId,
                targetReps: target.reps ?? slot?.repMin,
                perHand: target.perHand,
                doCues: doCues,
                dontCues: dontCues,
                loadStep: loadStep
            )
        }

        return PlanSummary(
            date: today,
            dayIndex: todayPlan.day.dayIndex,
            dayName: todayPlan.name,
            warmupNote: trimmed(todayPlan.plan.warmupNote),
            slots: slots,
            sessionWarnings: sessionWarnings,
            blockID: data.activeBlock?.id,
            sessionID: state.openSession?.id
        )
    }

    private static func collectSessionWarnings(
        data: TrainingData,
        banners: [TodayBanner],
        timeZone: TimeZone
    ) -> [String] {
        var warnings: [String] = []

        if let deload = banners.first(where: { $0.id == "deload" }) {
            if let message = trimmed(deload.message) {
                warnings.append("\(deload.title): \(message)")
            } else {
                warnings.append(deload.title)
            }
        }

        if let rest = banners.first(where: { $0.id == "rest" }) {
            if let message = trimmed(rest.message) {
                warnings.append("\(rest.title): \(message)")
            } else {
                warnings.append(rest.title)
            }
        }

        if let recentPain = latestPainNote(from: data.sessions, timeZone: timeZone) {
            warnings.append(recentPain)
        }

        return deduplicated(warnings)
    }

    /// Surfaces the pain note from the most recent completed or partial training
    /// session when it is anything other than `"none"`.
    private static func latestPainNote(from sessions: [SessionRecord], timeZone: TimeZone) -> String? {
        let latest = sessions
            .filter { $0.kind == "training" && ($0.status == "done" || $0.status == "partial") }
            .max { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date < rhs.date }
                return (lhs.createdAt ?? "") < (rhs.createdAt ?? "")
            }
        guard let latest, let pain = trimmed(latest.pain), pain.caseInsensitiveCompare("none") != .orderedSame else {
            return nil
        }
        return "Pain (\(TodayPlanner.display(latest.date, timeZone))): \(pain)"
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    private static func deduplicated(_ items: [String?]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in items {
            guard let text = item, !text.isEmpty, seen.insert(text).inserted else { continue }
            result.append(text)
        }
        return result
    }
}

enum WatchImportOutcome: Equatable, Sendable {
    case alreadyHandled
    case imported(insertedCount: Int, sessionID: String)
    case queuedForConfirmation
}

/// Persists unconfirmed Watch session summaries and deduplicates imports into
/// `TrainingStore`'s outbox using client-generated set IDs.
@MainActor
@Observable
final class WatchSessionInbox {
    private struct StoredState: Codable {
        var pending: [WatchSessionSummary] = []
        var processedIDs: [String] = []
        /// Always written empty. Older versions kept workouts here without an
        /// account and cannot read a file that lacks the key. What they saved
        /// is not used, because nothing says whose it was.
        var workoutsByDate: [String: WorkoutSummary] = [:]
        /// Account id to that account's workouts by date. Absent in older files.
        var workoutsByOwner: [String: [String: WorkoutSummary]]?
        /// Summary id to the account that was signed in when it was kept. Absent
        /// in files written by 1.0.0.
        var owners: [String: String]?
    }

    private struct EnqueueResult {
        let insertedCount: Int
        let unmatchedSets: [WatchCompletedSet]
        let skippedSets: [WatchCompletedSet]
        /// Watch sets whose number was already taken by a different phone set,
        /// so they were added after the last set of their exercise.
        let movedSets: [WatchCompletedSet]

        var allAccountedFor: Bool {
            unmatchedSets.isEmpty && skippedSets.isEmpty
        }
    }

    private struct AccountChanged: LocalizedError {
        var errorDescription: String? {
            "The signed-in account changed during the import, so the Apple Watch workout was kept pending."
        }
    }

    private enum TargetSession {
        case open(SessionRecord)
        case closed(SessionRecord)
        case none
    }

    private static let maxProcessedHistory = 200

    private(set) var pendingSummaries: [WatchSessionSummary] = []
    private(set) var lastError: String?
    /// Says when Watch sets were renumbered to go after the phone's own sets.
    private(set) var lastNotice: String?

    func dismissNotice() {
        lastNotice = nil
    }
    @ObservationIgnored private var processedIDs: [String] = []
    @ObservationIgnored private var inFlightIDs: Set<String> = []
    @ObservationIgnored private var workoutsByOwner: [String: [String: WorkoutSummary]] = [:]
    @ObservationIgnored private var owners: [String: String] = [:]
    @ObservationIgnored private var lastSaveSucceeded = true
    @ObservationIgnored private let fileURL: URL?

    init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let raw = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(StoredState.self, from: raw) {
            pendingSummaries = saved.pending
            processedIDs = saved.processedIDs
            workoutsByOwner = saved.workoutsByOwner ?? [:]
            owners = saved.owners ?? [:]
        }
    }

    /// The pending summaries this account may see and import. One kept with no
    /// owner (from 1.0.0) goes to whichever account handles it first.
    func pending(for userID: String?) -> [WatchSessionSummary] {
        pendingSummaries.filter { belongs($0.id, to: userID) }
    }

    private func belongs(_ summaryID: String, to userID: String?) -> Bool {
        guard let owner = owners[summaryID] else { return true }
        return owner == userID
    }

    static func defaultURL(in directory: URL) -> URL {
        directory.appending(path: "watch-inbox.json")
    }

    /// The Watch workout this account has for `date`. A summary still waiting
    /// in Log counts too, under the same rule as `pending(for:)`.
    func workoutSummary(for date: LocalDate, userID: String?) -> WorkoutSummary? {
        if let userID, let saved = workoutsByOwner[userID]?[date.description] {
            return saved
        }
        return pending(for: userID).first { $0.date == date }?.workout
    }

    private func recordWorkout(_ summary: WatchSessionSummary, owner: String?) {
        guard let owner else { return }
        workoutsByOwner[owner, default: [:]][summary.date.description] = summary.workout
    }

    /// True once `summaryID` is no longer in-flight and has been durably stored
    /// as either processed or pending on disk.
    func hasDurablyRecorded(_ summaryID: String) -> Bool {
        lastSaveSucceeded
            && !inFlightIDs.contains(summaryID)
            && (processedIDs.contains(summaryID) || pendingSummaries.contains(where: { $0.id == summaryID }))
    }

    /// Handles a completed Watch session. Single-flight per summary ID; if a
    /// matching open session exists, enqueues its sets through the outbox and
    /// marks the summary processed only once every completed set is inserted or
    /// already present. Otherwise keeps it pending for confirmation in Log.
    @discardableResult
    func receive(_ summary: WatchSessionSummary, store: TrainingStore) async -> WatchImportOutcome {
        if processedIDs.contains(summary.id) || inFlightIDs.contains(summary.id) {
            return .alreadyHandled
        }
        inFlightIDs.insert(summary.id)
        defer { inFlightIDs.remove(summary.id) }

        // Read once: the account can change while the import awaits.
        let userID = store.currentUserID
        guard belongs(summary.id, to: userID) else {
            storePending(summary, owner: nil)
            return .queuedForConfirmation
        }

        let target = resolveTargetSession(for: summary, store: store)

        if case .open(let targetSession) = target {
            if store.detail == nil {
                await store.open(targetSession.id)
            }

            if let detail = store.detail,
               detail.session.id == targetSession.id,
               detail.session.isOpen,
               detail.session.date == summary.date,
               !detail.exercises.isEmpty {
                do {
                    let result = try await enqueueSets(from: summary, into: detail, userID: userID, store: store)
                    if let notice = Self.movedNotice(result.movedSets) { lastNotice = notice }
                    if result.allAccountedFor {
                        markProcessed(summary.id)
                        pendingSummaries.removeAll { $0.id == summary.id }
                        recordWorkout(summary, owner: userID)
                        lastError = nil
                        save()
                        return .imported(insertedCount: result.insertedCount, sessionID: detail.session.id)
                    } else {
                        lastError = incompleteImportMessage(for: result)
                        storePending(summary, owner: userID)
                        return .queuedForConfirmation
                    }
                } catch {
                    lastError = ErrorText.message(for: error)
                    storePending(summary, owner: userID)
                    return .queuedForConfirmation
                }
            }
        }

        storePending(summary, owner: userID)
        return .queuedForConfirmation
    }

    /// Confirms a pending Watch summary from Log: targets the session for
    /// `summary.date` (and `summary.sessionID` when present), never starts a
    /// session for a different date or after the target session is closed, and
    /// clears the pending card only when every completed set is accounted for.
    @discardableResult
    func confirm(_ summaryID: String, today: TodayModel, store: TrainingStore) async -> Int {
        guard !processedIDs.contains(summaryID), !inFlightIDs.contains(summaryID) else { return 0 }
        guard let summary = pendingSummaries.first(where: { $0.id == summaryID }) else { return 0 }
        // Read once: the account can change while the import awaits.
        let userID = store.currentUserID
        guard belongs(summaryID, to: userID) else {
            lastError = "This Apple Watch workout was kept for another account, so it was not imported into this one."
            return 0
        }
        if owners[summaryID] == nil, let userID {
            owners[summaryID] = userID
            save()
        }
        inFlightIDs.insert(summaryID)
        defer { inFlightIDs.remove(summaryID) }
        lastError = nil

        let target = resolveTargetSession(for: summary, store: store)
        let targetSessionID: String

        switch target {
        case .closed(let closedSession):
            lastError = "The session for \(TodayPlanner.display(closedSession.date, store.timeZone)) is already finished, so these Apple Watch sets were kept pending."
            return 0

        case .open(let openSession):
            if store.detail?.session.id != openSession.id || store.detail?.exercises.isEmpty == true {
                await store.open(openSession.id)
            }
            targetSessionID = openSession.id

        case .none:
            guard summary.date == store.today else {
                lastError = "This Apple Watch workout is from \(TodayPlanner.display(summary.date, store.timeZone)), not today, and has no open session to import into."
                return 0
            }
            guard let startedID = await today.start() else {
                lastError = today.startProblem ?? "Start today's session first before importing sets from Apple Watch."
                return 0
            }
            targetSessionID = startedID
        }

        guard let detail = store.detail,
              detail.session.id == targetSessionID,
              detail.session.date == summary.date else {
            lastError = "Could not open the session for \(TodayPlanner.display(summary.date, store.timeZone)) to import Apple Watch sets."
            return 0
        }

        guard detail.session.isOpen else {
            lastError = "The session for \(TodayPlanner.display(detail.session.date, store.timeZone)) is already finished, so these Apple Watch sets were kept pending."
            return 0
        }

        guard !detail.exercises.isEmpty else {
            lastError = "Start today's session first before importing sets from Apple Watch."
            return 0
        }

        do {
            let result = try await enqueueSets(from: summary, into: detail, userID: userID, store: store)
            if let notice = Self.movedNotice(result.movedSets) { lastNotice = notice }
            if result.allAccountedFor {
                markProcessed(summary.id)
                pendingSummaries.removeAll { $0.id == summary.id }
                recordWorkout(summary, owner: userID)
                lastError = nil
                save()
            } else {
                lastError = incompleteImportMessage(for: result)
                recordWorkout(summary, owner: userID)
                save()
            }
            return result.insertedCount
        } catch {
            lastError = ErrorText.message(for: error)
            return 0
        }
    }

    func dismiss(_ summaryID: String) {
        guard !inFlightIDs.contains(summaryID) else { return }
        markProcessed(summaryID)
        pendingSummaries.removeAll { $0.id == summaryID }
        save()
    }

    private func resolveTargetSession(
        for summary: WatchSessionSummary,
        store: TrainingStore
    ) -> TargetSession {
        var allSessions = store.data?.sessions ?? []
        if let detailSession = store.detail?.session {
            if let index = allSessions.firstIndex(where: { $0.id == detailSession.id }) {
                if !detailSession.isOpen && allSessions[index].isOpen {
                    allSessions[index] = detailSession
                }
            } else {
                allSessions.append(detailSession)
            }
        }

        if let sessionID = summary.sessionID,
           let byID = allSessions.first(where: { $0.id == sessionID }) {
            if byID.date == summary.date {
                return byID.isOpen ? .open(byID) : .closed(byID)
            }
            if !byID.isOpen {
                return .closed(byID)
            }
        }

        let sameDate = allSessions.filter { $0.date == summary.date && $0.kind == "training" }
        if let dayIndex = summary.dayIndex,
           let openSameDay = sameDate.first(where: { $0.isOpen && $0.dayIndex == dayIndex }) {
            return .open(openSameDay)
        }
        if let openAny = sameDate.first(where: \.isOpen) {
            return .open(openAny)
        }
        if let dayIndex = summary.dayIndex,
           let closedSameDay = sameDate.first(where: { !$0.isOpen && $0.dayIndex == dayIndex }) {
            return .closed(closedSameDay)
        }
        if let closedAny = sameDate.first(where: { !$0.isOpen }) {
            return .closed(closedAny)
        }
        return .none
    }

    private func enqueueSets(
        from summary: WatchSessionSummary,
        into detail: SessionDetail,
        userID: String?,
        store: TrainingStore
    ) async throws -> EnqueueResult {
        let sessionExerciseIDs = Set(detail.exercises.map(\.id))
        var existingIDs = Set(detail.sets.map(\.id))
        var takenNumbers: [String: Set<Int>] = [:]
        for set in detail.sets {
            takenNumbers[set.sessionExerciseID, default: []].insert(set.setNo)
        }
        var outboxNumberByID: [String: (exercise: String, setNo: Int)] = [:]

        let queued = await store.outbox.all
        // Nothing waits between here and choosing the outbox to save into, so
        // the sets cannot reach another account's queue after this check.
        guard store.currentUserID == userID else { throw AccountChanged() }
        for write in queued where write.table == "sets" {
            switch write.action {
            case .insert:
                for row in write.decodedBody([SetInsert].self) ?? [] {
                    guard sessionExerciseIDs.contains(row.sessionExerciseID) else { continue }
                    existingIDs.insert(row.id)
                    takenNumbers[row.sessionExerciseID, default: []].insert(row.setNo)
                    outboxNumberByID[row.id] = (row.sessionExerciseID, row.setNo)
                }
            case .delete:
                for id in write.rowIDs {
                    existingIDs.remove(id)
                    if let taken = outboxNumberByID.removeValue(forKey: id) {
                        takenNumbers[taken.exercise]?.remove(taken.setNo)
                    }
                }
            case .update:
                break
            }
        }

        let sortedSets = summary.completedSets.sorted {
            if $0.slotPosition != $1.slotPosition { return $0.slotPosition < $1.slotPosition }
            return $0.setNumber < $1.setNumber
        }

        var inserts: [(row: SetInsert, label: String)] = []
        var unmatchedSets: [WatchCompletedSet] = []
        var skippedSets: [WatchCompletedSet] = []
        var movedSets: [WatchCompletedSet] = []

        for completed in sortedSets {
            // The same id is the same set sent again: a true duplicate.
            if existingIDs.contains(completed.id) {
                continue
            }
            guard let exercise = matchExercise(for: completed, in: detail.exercises) else {
                unmatchedSets.append(completed)
                continue
            }
            if exercise.isSkipped {
                skippedSets.append(completed)
                continue
            }
            let taken = takenNumbers[exercise.id] ?? []
            var setNo = completed.setNumber
            if taken.contains(setNo) {
                // A different set already has this number; never overwrite it.
                setNo = (taken.max() ?? 0) + 1
                var moved = completed
                moved.setNumber = setNo
                movedSets.append(moved)
            }
            let insert = SetInsert(
                id: completed.id,
                sessionExerciseID: exercise.id,
                setNo: setNo,
                weight: completed.weight,
                unit: completed.unit ?? exercise.targetUnit,
                reps: completed.reps,
                partial: completed.partial
            )
            inserts.append((row: insert, label: "Apple Watch set: \(completed.exerciseName), set \(setNo)"))
            existingIDs.insert(insert.id)
            takenNumbers[exercise.id, default: []].insert(setNo)
        }

        // One write per set, so a set the database refuses fails alone and the
        // others still land. All of them are saved to disk in one go.
        if !inserts.isEmpty {
            let writes = try inserts.map { pending in
                try PendingWrite.insert(
                    into: "sets",
                    [pending.row],
                    queuedAt: store.now(),
                    ownerUserID: userID,
                    groupID: detail.session.id,
                    label: pending.label
                )
            }
            let stamped = try await store.enqueue(writes)
            if store.currentUserID == userID {
                for write in stamped {
                    store.apply(write)
                }
                store.flushSoon()
            }
        }

        return EnqueueResult(
            insertedCount: inserts.count,
            unmatchedSets: unmatchedSets,
            skippedSets: skippedSets,
            movedSets: movedSets
        )
    }

    static func movedNotice(_ moved: [WatchCompletedSet]) -> String? {
        switch moved.count {
        case 0: nil
        case 1: "1 Watch set was added after your phone sets."
        default: "\(moved.count) Watch sets were added after your phone sets."
        }
    }

    private func incompleteImportMessage(for result: EnqueueResult) -> String {
        let skippedNames = uniqueExerciseNames(from: result.skippedSets)
        let unmatchedNames = uniqueExerciseNames(from: result.unmatchedSets)
        if !skippedNames.isEmpty, !unmatchedNames.isEmpty {
            return "Some Apple Watch sets were kept pending because \(skippedNames) is skipped and \(unmatchedNames) does not match this session."
        }
        if !skippedNames.isEmpty {
            return "Some Apple Watch sets were kept pending because \(skippedNames) is skipped in this session. Unskip to import, or dismiss."
        }
        if !unmatchedNames.isEmpty {
            return "Some Apple Watch sets (\(unmatchedNames)) do not match exercises in this session and were kept pending."
        }
        return "Some Apple Watch sets could not be imported and were kept pending."
    }

    private func uniqueExerciseNames(from sets: [WatchCompletedSet]) -> String {
        var seen: Set<String> = []
        var names: [String] = []
        for set in sets where seen.insert(set.exerciseName).inserted {
            names.append(set.exerciseName)
        }
        return names.joined(separator: ", ")
    }

    private func matchExercise(
        for completed: WatchCompletedSet,
        in exercises: [SessionExerciseRecord]
    ) -> SessionExerciseRecord? {
        if let slotID = completed.slotID, let bySlot = exercises.first(where: { $0.slotID == slotID }) {
            return bySlot
        }
        if let exerciseID = completed.exerciseID, let byExercise = exercises.first(where: { $0.exerciseID == exerciseID }) {
            return byExercise
        }
        guard completed.slotID == nil, completed.exerciseID == nil else {
            return nil
        }
        return exercises.first { $0.position == completed.slotPosition }
    }

    /// Keeps the summary for later. The first account to keep it owns it; a nil
    /// owner leaves any existing owner as it is.
    private func storePending(_ summary: WatchSessionSummary, owner: String?) {
        if owners[summary.id] == nil, let owner {
            owners[summary.id] = owner
        }
        if let index = pendingSummaries.firstIndex(where: { $0.id == summary.id }) {
            pendingSummaries[index] = summary
        } else {
            pendingSummaries.insert(summary, at: 0)
        }
        recordWorkout(summary, owner: owners[summary.id])
        save()
    }

    private func markProcessed(_ id: String) {
        owners[id] = nil
        guard !processedIDs.contains(id) else { return }
        processedIDs.append(id)
        if processedIDs.count > Self.maxProcessedHistory {
            processedIDs.removeFirst(processedIDs.count - Self.maxProcessedHistory)
        }
    }

    @discardableResult
    private func save() -> Bool {
        guard let fileURL else {
            lastSaveSucceeded = true
            return true
        }
        let state = StoredState(pending: pendingSummaries, processedIDs: processedIDs, workoutsByOwner: workoutsByOwner, owners: owners)
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: fileURL, options: [.atomic])
            lastSaveSucceeded = true
            return true
        } catch {
            lastSaveSucceeded = false
            return false
        }
    }
}

/// Phone-side WatchConnectivity coordinator. Pushes today's computed plan via
/// `updateApplicationContext` whenever Today loads or changes, and receives
/// completed workout summaries from the Watch.
@MainActor
@Observable
final class WatchSync {
    let inbox: WatchSessionInbox
    private(set) var lastSyncedPlan: PlanSummary?

    @ObservationIgnored private let training: TrainingStore
    @ObservationIgnored private let today: TodayModel
    @ObservationIgnored private var delegateBridge: SessionBridgeDelegate?

    init(training: TrainingStore, today: TodayModel, inboxURL: URL? = nil) {
        self.training = training
        self.today = today
        self.inbox = WatchSessionInbox(fileURL: inboxURL)
        activateSessionIfSupported()
    }

    var pendingSummaries: [WatchSessionSummary] {
        inbox.pending(for: training.currentUserID)
    }

    func workoutSummary(for date: LocalDate) -> WorkoutSummary? {
        inbox.workoutSummary(for: date, userID: training.currentUserID)
    }

    /// Recomputes today's `PlanSummary` and sends it via `updateApplicationContext`
    /// if it differs from the last sent payload.
    func syncTodayPlan(force: Bool = false) {
        guard let plan = currentPlanSummary() else { return }
        if !force, plan == lastSyncedPlan { return }
        pushToWatch(plan)
    }

    @discardableResult
    func confirmPending(_ summaryID: String) async -> Int {
        let count = await inbox.confirm(summaryID, today: today, store: training)
        syncTodayPlan()
        return count
    }

    func dismissPending(_ summaryID: String) {
        inbox.dismiss(summaryID)
    }

    private func currentPlanSummary() -> PlanSummary? {
        guard let data = training.data else { return nil }
        return WatchPlanBuilder.build(
            data: data,
            state: today.state,
            today: training.today,
            timeZone: training.timeZone,
            engine: training.engine
        )
    }

    private func pushToWatch(_ plan: PlanSummary) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        do {
            let payload = try WatchMessage.todayPlan(plan).dictionary()
            try session.updateApplicationContext(payload)
            lastSyncedPlan = plan
        } catch {}
    }

    private func handleIncoming(_ message: WatchMessage) async -> [String: Any]? {
        switch message {
        case .requestPlan:
            if training.data == nil {
                await training.restoreSavedIfNeeded()
            }
            guard let plan = currentPlanSummary() else { return nil }
            pushToWatch(plan)
            return try? WatchMessage.todayPlan(plan).dictionary()
        case .sessionCompleted(let summary):
            if training.data == nil {
                await training.restoreSavedIfNeeded()
            }
            _ = await inbox.receive(summary, store: training)
            if inbox.hasDurablyRecorded(summary.id) {
                acknowledgeOnWatch(summary.id)
            }
            return nil
        case .todayPlan, .sessionAcknowledged:
            return nil
        }
    }

    private func acknowledgeOnWatch(_ summaryID: String) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        guard let payload = try? WatchMessage.sessionAcknowledged(summaryID).dictionary() else { return }
        session.transferUserInfo(payload)
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
    }

    private func encodedCurrentPlanForWatch() async -> Data? {
        if training.data == nil {
            await training.restoreSavedIfNeeded()
        }
        guard let plan = currentPlanSummary() else { return nil }
        pushToWatch(plan)
        return try? WatchMessage.todayPlan(plan).encoded()
    }

    private func activateSessionIfSupported() {
        guard WCSession.isSupported() else { return }
        let bridge = SessionBridgeDelegate(
            onActivated: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.syncTodayPlan(force: true)
                }
            },
            onMessage: { [weak self] message in
                Task { @MainActor [weak self] in
                    _ = await self?.handleIncoming(message)
                }
            },
            onRequestPlan: { [weak self] in
                await Task { @MainActor [weak self] in
                    await self?.encodedCurrentPlanForWatch()
                }.value
            }
        )
        delegateBridge = bridge
        let session = WCSession.default
        session.delegate = bridge
        session.activate()
    }
}

private final class SessionBridgeDelegate: NSObject, WCSessionDelegate, @unchecked Sendable {
    private let onActivated: @Sendable () -> Void
    private let onMessage: @Sendable (WatchMessage) -> Void
    private let onRequestPlan: @Sendable () async -> Data?

    init(
        onActivated: @escaping @Sendable () -> Void,
        onMessage: @escaping @Sendable (WatchMessage) -> Void,
        onRequestPlan: @escaping @Sendable () async -> Data?
    ) {
        self.onActivated = onActivated
        self.onMessage = onMessage
        self.onRequestPlan = onRequestPlan
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        if activationState == .activated {
            onActivated()
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if let decoded = try? WatchMessage(dictionary: message) {
            onMessage(decoded)
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        guard let decoded = try? WatchMessage(dictionary: message) else {
            replyHandler([:])
            return
        }
        if case .requestPlan = decoded {
            let reply = ReplyBox(replyHandler)
            let fetch = onRequestPlan
            Task {
                if let data = await fetch() {
                    reply.send([WatchMessage.payloadKey: data])
                } else {
                    reply.send([:])
                }
            }
            return
        }
        onMessage(decoded)
        replyHandler([:])
    }

    func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        if let decoded = try? WatchMessage(data: messageData) {
            onMessage(decoded)
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        if let decoded = try? WatchMessage(dictionary: userInfo) {
            onMessage(decoded)
        }
    }
}

private final class ReplyBox: @unchecked Sendable {
    private let handler: ([String: Any]) -> Void

    init(_ handler: @escaping ([String: Any]) -> Void) {
        self.handler = handler
    }

    func send(_ dictionary: [String: Any]) {
        handler(dictionary)
    }
}

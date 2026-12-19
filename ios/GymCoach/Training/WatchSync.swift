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
        timeZone: TimeZone
    ) -> PlanSummary? {
        guard case .plan(let todayPlan) = state.content else { return nil }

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
                dontCues: dontCues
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
        var workoutsByDate: [String: WorkoutSummary] = [:]
    }

    private static let maxProcessedHistory = 200

    private(set) var pendingSummaries: [WatchSessionSummary] = []
    private(set) var lastError: String?
    @ObservationIgnored private var processedIDs: [String] = []
    @ObservationIgnored private var workoutsByDate: [String: WorkoutSummary] = [:]
    @ObservationIgnored private let fileURL: URL?

    init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let raw = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(StoredState.self, from: raw) {
            pendingSummaries = saved.pending
            processedIDs = saved.processedIDs
            workoutsByDate = saved.workoutsByDate
        }
    }

    static func defaultURL(in directory: URL) -> URL {
        directory.appending(path: "watch-inbox.json")
    }

    func workoutSummary(for date: LocalDate) -> WorkoutSummary? {
        workoutsByDate[date.description]
    }

    func recordWorkoutOnly(_ summary: WorkoutSummary, for date: LocalDate) {
        workoutsByDate[date.description] = summary
        save()
    }

    /// Handles a completed Watch session. If a matching phone session is open,
    /// enqueues its sets directly through the outbox without duplicates;
    /// otherwise keeps it pending so the owner can confirm in Log.
    @discardableResult
    func receive(_ summary: WatchSessionSummary, store: TrainingStore) async -> WatchImportOutcome {
        if processedIDs.contains(summary.id) {
            return .alreadyHandled
        }

        if store.detail == nil,
           let open = store.data?.sessions.first(where: { $0.date == summary.date && $0.isOpen }) {
            await store.open(open.id)
        }

        if let detail = store.detail,
           detail.session.isOpen,
           detail.session.date == summary.date,
           !detail.exercises.isEmpty {
            do {
                let inserted = try await enqueueSets(from: summary, into: detail, store: store)
                markProcessed(summary.id)
                pendingSummaries.removeAll { $0.id == summary.id }
                workoutsByDate[summary.date.description] = summary.workout
                lastError = nil
                save()
                return .imported(insertedCount: inserted, sessionID: detail.session.id)
            } catch {
                lastError = ErrorText.message(for: error)
                storePending(summary)
                return .queuedForConfirmation
            }
        }

        storePending(summary)
        return .queuedForConfirmation
    }

    /// Confirms a pending Watch summary from Log: starts today's session if none
    /// is open, enqueues the Watch's completed sets via the outbox, and clears it.
    @discardableResult
    func confirm(_ summaryID: String, today: TodayModel, store: TrainingStore) async -> Int {
        guard let summary = pendingSummaries.first(where: { $0.id == summaryID }) else { return 0 }
        lastError = nil

        if store.detail == nil || store.detail?.session.isOpen == false {
            if let open = store.data?.sessions.first(where: { $0.date == summary.date && $0.isOpen }) {
                await store.open(open.id)
            } else {
                _ = await today.start()
            }
        }

        guard let detail = store.detail, detail.session.isOpen, !detail.exercises.isEmpty else {
            lastError = "Start today's session first before importing sets from Apple Watch."
            return 0
        }

        do {
            let inserted = try await enqueueSets(from: summary, into: detail, store: store)
            markProcessed(summary.id)
            pendingSummaries.removeAll { $0.id == summary.id }
            workoutsByDate[summary.date.description] = summary.workout
            save()
            return inserted
        } catch {
            lastError = ErrorText.message(for: error)
            return 0
        }
    }

    func dismiss(_ summaryID: String) {
        markProcessed(summaryID)
        pendingSummaries.removeAll { $0.id == summaryID }
        save()
    }

    private func enqueueSets(
        from summary: WatchSessionSummary,
        into detail: SessionDetail,
        store: TrainingStore
    ) async throws -> Int {
        var existingIDs = Set(detail.sets.map(\.id))
        var existingSlots = Set(detail.sets.map { "\($0.sessionExerciseID)|\($0.setNo)" })

        for write in await store.outbox.all where write.table == "sets" && write.action == .insert {
            for row in write.decodedBody([SetInsert].self) ?? [] {
                existingIDs.insert(row.id)
                existingSlots.insert("\(row.sessionExerciseID)|\(row.setNo)")
            }
        }

        let sortedSets = summary.completedSets.sorted {
            if $0.slotPosition != $1.slotPosition { return $0.slotPosition < $1.slotPosition }
            return $0.setNumber < $1.setNumber
        }

        var inserts: [SetInsert] = []
        for completed in sortedSets {
            guard let exercise = matchExercise(for: completed, in: detail.exercises), !exercise.isSkipped else {
                continue
            }
            let slotKey = "\(exercise.id)|\(completed.setNumber)"
            guard !existingIDs.contains(completed.id), !existingSlots.contains(slotKey) else {
                continue
            }
            let insert = SetInsert(
                id: completed.id,
                sessionExerciseID: exercise.id,
                setNo: completed.setNumber,
                weight: completed.weight,
                unit: completed.unit ?? exercise.targetUnit,
                reps: completed.reps,
                partial: completed.partial
            )
            inserts.append(insert)
            existingIDs.insert(insert.id)
            existingSlots.insert(slotKey)
        }

        guard !inserts.isEmpty else { return 0 }

        let write = try PendingWrite.insert(
            into: "sets",
            inserts,
            queuedAt: store.now(),
            ownerUserID: store.currentUserID,
            groupID: detail.session.id
        )
        let stamped = try await store.enqueue(write)
        store.apply(stamped)
        store.flushSoon()
        return inserts.count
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
        return exercises.first { $0.position == completed.slotPosition }
    }

    private func storePending(_ summary: WatchSessionSummary) {
        if let index = pendingSummaries.firstIndex(where: { $0.id == summary.id }) {
            pendingSummaries[index] = summary
        } else {
            pendingSummaries.insert(summary, at: 0)
        }
        workoutsByDate[summary.date.description] = summary.workout
        save()
    }

    private func markProcessed(_ id: String) {
        guard !processedIDs.contains(id) else { return }
        processedIDs.append(id)
        if processedIDs.count > Self.maxProcessedHistory {
            processedIDs.removeFirst(processedIDs.count - Self.maxProcessedHistory)
        }
    }

    private func save() {
        guard let fileURL else { return }
        let state = StoredState(pending: pendingSummaries, processedIDs: processedIDs, workoutsByDate: workoutsByDate)
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: fileURL, options: [.atomic])
        } catch {}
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
        inbox.pendingSummaries
    }

    func workoutSummary(for date: LocalDate) -> WorkoutSummary? {
        inbox.workoutSummary(for: date)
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
            timeZone: training.timeZone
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
            return nil
        case .workoutFinished(let workout):
            inbox.recordWorkoutOnly(workout, for: training.today)
            return nil
        case .todayPlan:
            return nil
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

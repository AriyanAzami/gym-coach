import Foundation
import GymCoachCore
import Observation
import SwiftUI
import UserNotifications
import WatchKit

enum WatchDeliveryStatus: Equatable {
    case acknowledgedByPhone
    case transferredPendingAck
    case savedLocallyQueued
    case saveFailed
}

struct WatchRestState: Equatable {
    let exerciseName: String
    let nextPrompt: String
    let totalSeconds: Int
    let endsAt: Date
    let advanceToPage: Int?
    var warningPlayed = false
    var notificationScheduled = false
}

@MainActor
protocol WatchRestNotifying: AnyObject {
    func scheduleRestEnd(at endsAt: Date, title: String, body: String)
    func cancelRestEnd()
}

/// Schedules a local notification at the end of rest when no `HKWorkoutSession`
/// is active to keep the Watch app awake with the wrist down.
@MainActor
final class WatchNotificationRestNotifier: WatchRestNotifying {
    nonisolated private static let identifier = "watch-rest"
    private var requestedAuthorization = false

    func scheduleRestEnd(at endsAt: Date, title: String, body: String) {
        let interval = endsAt.timeIntervalSinceNow
        guard interval > 0 else { return }
        if !requestedAuthorization {
            requestedAuthorization = true
            Self.requestPermission()
        }
        Self.schedule(after: max(1, interval), title: title, body: body)
    }

    func cancelRestEnd() {
        Self.cancel()
    }

    private nonisolated static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private nonisolated static func schedule(after seconds: TimeInterval, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)) { _ in }
    }

    private nonisolated static func cancel() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}

/// Active guided session state on Apple Watch: tracks current exercise page,
/// Digital Crown rep adjustments, completed sets with client UUIDs, and the
/// automatic rest timer driven from `endsAt`.
@MainActor
@Observable
final class GuidedWorkoutModel {
    let plan: PlanSummary
    let startedAt: Date
    let workoutManager: WatchWorkoutManager

    var currentPage = 0
    private(set) var completedSets: [WatchCompletedSet] = []
    private(set) var activeRest: WatchRestState?
    private(set) var isFinishing = false

    /// Per-slot Digital Crown rep drafts keyed by `slot.position`.
    var repsByPosition: [Int: Double]
    /// Per-slot weight drafts keyed by `slot.position`; they start at the target.
    var loadsByPosition: [Int: WatchLoadDraft]

    @ObservationIgnored private let onFinished: @MainActor (WatchSessionSummary) -> Void
    @ObservationIgnored private let restNotifier: any WatchRestNotifying
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var restTask: Task<Void, Never>?

    init(
        plan: PlanSummary,
        startedAt: Date = Date(),
        workoutManager: WatchWorkoutManager,
        restNotifier: any WatchRestNotifying = WatchNotificationRestNotifier(),
        now: @escaping () -> Date = Date.init,
        onFinished: @escaping @MainActor (WatchSessionSummary) -> Void
    ) {
        self.plan = plan
        self.startedAt = startedAt
        self.workoutManager = workoutManager
        self.restNotifier = restNotifier
        self.now = now
        self.onFinished = onFinished
        var initialReps: [Int: Double] = [:]
        var initialLoads: [Int: WatchLoadDraft] = [:]
        for slot in plan.slots {
            initialReps[slot.position] = Double(max(1, slot.resolvedTargetReps))
            initialLoads[slot.position] = WatchLoadDraft(slot: slot)
        }
        self.repsByPosition = initialReps
        self.loadsByPosition = initialLoads
    }

    var finishPageIndex: Int {
        plan.slots.count
    }

    var totalPlannedSets: Int {
        plan.slots.reduce(0) { $0 + max(0, $1.sets) }
    }

    var allPlannedSetsCompleted: Bool {
        !plan.slots.isEmpty && plan.slots.allSatisfy { completedCount(for: $0) >= $0.sets }
    }

    func completedCount(for slot: PlanSlot) -> Int {
        completedSets.filter { $0.slotPosition == slot.position }.count
    }

    func repsValue(for slot: PlanSlot) -> Double {
        repsByPosition[slot.position] ?? Double(max(1, slot.resolvedTargetReps))
    }

    func setReps(_ value: Double, for slot: PlanSlot) {
        repsByPosition[slot.position] = min(max(1, value.rounded()), 50)
    }

    func adjustReps(by delta: Int, for slot: PlanSlot) {
        setReps(repsValue(for: slot) + Double(delta), for: slot)
        WKInterfaceDevice.current().play(.click)
    }

    func load(for slot: PlanSlot) -> WatchLoadDraft {
        loadsByPosition[slot.position] ?? WatchLoadDraft(slot: slot)
    }

    func setLoadSteps(_ steps: Int, for slot: PlanSlot) {
        var draft = load(for: slot)
        draft.setSteps(steps)
        loadsByPosition[slot.position] = draft
    }

    func adjustLoad(bySteps delta: Int, for slot: PlanSlot) {
        var draft = load(for: slot)
        draft.adjust(by: delta)
        loadsByPosition[slot.position] = draft
        WKInterfaceDevice.current().play(.click)
    }

    /// Logs one set for `slot` at the Crown-adjusted reps and weight, and
    /// automatically starts the slot's rest countdown (when configured).
    func completeSet(for slot: PlanSlot, pageIndex: Int) {
        let setNumber = completedCount(for: slot) + 1
        let reps = max(1, Int(repsValue(for: slot).rounded()))
        let completed = WatchCompletedSet(
            id: RowID.make(),
            slot: slot,
            setNumber: setNumber,
            reps: reps,
            load: load(for: slot),
            completedAt: now()
        )
        completedSets.append(completed)

        if allPlannedSetsCompleted {
            cancelRest()
            WKInterfaceDevice.current().play(.success)
            currentPage = finishPageIndex
            return
        }

        let slotFinished = setNumber >= slot.sets
        let nextPage = slotFinished ? nextUnfinishedPage(after: pageIndex) : nil
        let nextPrompt = promptAfter(slot: slot, setNumber: setNumber, nextPage: nextPage)

        if let restSeconds = slot.restSeconds, restSeconds > 0 {
            startRest(
                seconds: restSeconds,
                exerciseName: slot.exerciseName,
                nextPrompt: nextPrompt,
                advanceToPage: nextPage
            )
        } else {
            WKInterfaceDevice.current().play(.success)
            if let nextPage {
                currentPage = nextPage
            }
        }
    }

    func skipRest() {
        let nextPage = activeRest?.advanceToPage
        cancelRest()
        if let nextPage {
            currentPage = nextPage
        }
    }

    /// Reconciles active rest against `endsAt` (called on foreground resume,
    /// clock expiry, and task wakeup) so haptics and page advance recover even
    /// after watchOS suspends the app with the wrist down.
    func syncRest() {
        guard var rest = activeRest else { return }
        let schedule = WatchRestSchedule(
            totalSeconds: rest.totalSeconds,
            endsAt: rest.endsAt,
            warningPlayed: rest.warningPlayed
        )

        switch schedule.evaluate(at: now()) {
        case .finished(let playHaptic):
            let nextPage = rest.advanceToPage
            cancelRest()
            if playHaptic {
                WKInterfaceDevice.current().play(.success)
            }
            if let nextPage {
                currentPage = nextPage
            }

        case .playWarning(let remainingSeconds):
            rest.warningPlayed = true
            activeRest = rest
            WKInterfaceDevice.current().play(.notification)
            scheduleRestWakeup(after: remainingSeconds)

        case .waitForWarning(let secondsUntilWarning):
            scheduleRestWakeup(after: secondsUntilWarning)

        case .waitForEnd(let remainingSeconds):
            scheduleRestWakeup(after: remainingSeconds)
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            syncRest()
        case .inactive, .background:
            ensureNotificationFallbackIfNeeded()
        @unknown default:
            break
        }
    }

    func finishWorkout() async {
        guard !isFinishing else { return }
        isFinishing = true
        cancelRest()
        let endedAt = now()
        let workoutSummary = await workoutManager.finish(at: endedAt)
        WKInterfaceDevice.current().play(.success)
        let summary = WatchSessionSummary(
            id: RowID.make(),
            date: plan.date,
            dayIndex: plan.dayIndex,
            dayName: plan.dayName,
            startedAt: startedAt,
            endedAt: endedAt,
            completedSets: completedSets,
            workout: workoutSummary,
            sessionID: plan.sessionID
        )
        onFinished(summary)
    }

    private func startRest(seconds: Int, exerciseName: String, nextPrompt: String, advanceToPage: Int?) {
        cancelRest()
        let endsAt = now().addingTimeInterval(TimeInterval(seconds))
        var rest = WatchRestState(
            exerciseName: exerciseName,
            nextPrompt: nextPrompt,
            totalSeconds: seconds,
            endsAt: endsAt,
            advanceToPage: advanceToPage
        )
        if !workoutManager.isRecordingHealthWorkout {
            restNotifier.scheduleRestEnd(at: endsAt, title: "Rest over", body: nextPrompt)
            rest.notificationScheduled = true
        }
        activeRest = rest
        WKInterfaceDevice.current().play(.start)
        syncRest()
    }

    private func ensureNotificationFallbackIfNeeded() {
        guard var rest = activeRest,
              !workoutManager.isRecordingHealthWorkout,
              !rest.notificationScheduled,
              rest.endsAt.timeIntervalSince(now()) > 0 else { return }
        restNotifier.scheduleRestEnd(at: rest.endsAt, title: "Rest over", body: rest.nextPrompt)
        rest.notificationScheduled = true
        activeRest = rest
    }

    private func scheduleRestWakeup(after delay: TimeInterval) {
        restTask?.cancel()
        let wait = max(0, delay)
        restTask = Task { [weak self] in
            if wait > 0 {
                try? await Task.sleep(for: .seconds(wait))
            }
            guard !Task.isCancelled else { return }
            self?.syncRest()
        }
    }

    private func cancelRest() {
        restTask?.cancel()
        restTask = nil
        activeRest = nil
        restNotifier.cancelRestEnd()
    }

    private func nextUnfinishedPage(after index: Int) -> Int? {
        guard !plan.slots.isEmpty else { return nil }
        for offset in 1...plan.slots.count {
            let candidate = (index + offset) % plan.slots.count
            let slot = plan.slots[candidate]
            if completedCount(for: slot) < slot.sets {
                return candidate
            }
        }
        return finishPageIndex
    }

    private func promptAfter(slot: PlanSlot, setNumber: Int, nextPage: Int?) -> String {
        if let nextPage, nextPage < plan.slots.count {
            return "Next: \(plan.slots[nextPage].exerciseName)"
        }
        if nextPage == finishPageIndex {
            return "Ready to finish"
        }
        return "Set \(setNumber + 1) of \(slot.sets)"
    }
}

/// Top-level Watch app state shared between SwiftUI views and App Intents.
@MainActor
@Observable
final class WatchAppModel {
    static let shared = WatchAppModel()

    enum Route {
        case today
        case guided(GuidedWorkoutModel)
        case summary(WatchSessionSummary, savedToHealth: Bool)
    }

    private(set) var plan: PlanSummary?
    private(set) var route: Route = .today
    private(set) var pendingSummaries: [WatchSessionSummary]
    private(set) var statusMessage: String?
    private(set) var acknowledgedSummaryIDs: Set<String> = []
    private(set) var transferredSummaryIDs: Set<String> = []
    private(set) var failedPersistenceIDs: Set<String> = []

    @ObservationIgnored private let planStore: WatchPlanStore
    @ObservationIgnored private let pendingStore: WatchPendingSummaryStore
    @ObservationIgnored private let workoutManager: WatchWorkoutManager
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let timeZone: () -> TimeZone
    @ObservationIgnored private var connectivity: WatchConnectivityClient?

    init(
        planStore: WatchPlanStore = WatchPlanStore(),
        pendingStore: WatchPendingSummaryStore = WatchPendingSummaryStore(),
        workoutManager: WatchWorkoutManager = WatchWorkoutManager(),
        now: @escaping () -> Date = Date.init,
        timeZone: @escaping () -> TimeZone = { .autoupdatingCurrent }
    ) {
        self.planStore = planStore
        self.pendingStore = pendingStore
        self.workoutManager = workoutManager
        self.now = now
        self.timeZone = timeZone
        self.plan = planStore.load()
        self.pendingSummaries = pendingStore.load()
        self.connectivity = WatchConnectivityClient(
            onPlanReceived: { [weak self] incoming in
                self?.receive(plan: incoming)
            },
            onSummaryAcknowledged: { [weak self] summaryID in
                self?.handleSummaryAcknowledged(summaryID)
            },
            onActivated: { [weak self] in
                self?.flushPendingSummaries()
            },
            onTransferFailed: { [weak self] summaryID in
                self?.handleTransferFailed(summaryID)
            }
        )
    }

    var today: LocalDate {
        LocalDate(now(), timeZone: timeZone())
    }

    var isPlanForToday: Bool {
        plan?.isForDate(today) == true
    }

    var isPlanStale: Bool {
        guard let plan else { return false }
        return !plan.isForDate(today)
    }

    func formattedDate(_ date: LocalDate) -> String {
        let tz = timeZone()
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.timeZone = tz
        return date.startOfDay(in: tz).formatted(style)
    }

    func deliveryStatus(for summaryID: String) -> WatchDeliveryStatus {
        if acknowledgedSummaryIDs.contains(summaryID) {
            return .acknowledgedByPhone
        }
        if transferredSummaryIDs.contains(summaryID) {
            return .transferredPendingAck
        }
        if pendingSummaries.contains(where: { $0.id == summaryID }) {
            return .savedLocallyQueued
        }
        if failedPersistenceIDs.contains(summaryID) {
            return .saveFailed
        }
        return .savedLocallyQueued
    }

    func refreshPlan() {
        connectivity?.requestPlan()
    }

    func flushPendingSummaries() {
        for summary in pendingSummaries where !transferredSummaryIDs.contains(summary.id) {
            if connectivity?.sendCompletedSession(summary) == true {
                transferredSummaryIDs.insert(summary.id)
            }
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        if case .guided(let session) = route {
            session.handleScenePhase(phase)
        }
        if phase == .active {
            flushPendingSummaries()
            if case .today = route {
                refreshPlan()
            }
        }
    }

    @discardableResult
    func startSession() -> Bool {
        if case .guided = route { return true }
        guard let plan, !plan.slots.isEmpty else {
            statusMessage = "No plan synced for today. Open Gym Coach on your iPhone to sync."
            refreshPlan()
            return false
        }
        guard plan.isForDate(today) else {
            statusMessage = "Saved plan is from \(formattedDate(plan.date)), not today. Requesting today's plan from your iPhone."
            refreshPlan()
            return false
        }

        statusMessage = nil
        let startedAt = now()
        let guided = GuidedWorkoutModel(
            plan: plan,
            startedAt: startedAt,
            workoutManager: workoutManager,
            now: now
        ) { [weak self] summary in
            self?.finishAndPersist(summary)
        }
        route = .guided(guided)
        WKInterfaceDevice.current().play(.start)
        workoutManager.beginStart(at: startedAt)
        return true
    }

    func returnToToday() {
        route = .today
        flushPendingSummaries()
        refreshPlan()
    }

    private func finishAndPersist(_ summary: WatchSessionSummary) {
        do {
            pendingSummaries = try pendingStore.save(summary)
            failedPersistenceIDs.remove(summary.id)
        } catch {
            failedPersistenceIDs.insert(summary.id)
        }

        if connectivity?.sendCompletedSession(summary) == true {
            transferredSummaryIDs.insert(summary.id)
        }
        route = .summary(summary, savedToHealth: workoutManager.savedToHealth)
    }

    private func handleSummaryAcknowledged(_ summaryID: String) {
        acknowledgedSummaryIDs.insert(summaryID)
        transferredSummaryIDs.remove(summaryID)
        failedPersistenceIDs.remove(summaryID)
        if let remaining = try? pendingStore.acknowledge(summaryID) {
            pendingSummaries = remaining
        } else {
            pendingSummaries.removeAll { $0.id == summaryID }
        }
    }

    private func handleTransferFailed(_ summaryID: String) {
        transferredSummaryIDs.remove(summaryID)
    }

    private func receive(plan incoming: PlanSummary) {
        plan = incoming
        planStore.save(incoming)
        if incoming.isForDate(today) {
            statusMessage = nil
        } else {
            statusMessage = "Synced plan is from \(formattedDate(incoming.date)), not today. Open Gym Coach on your iPhone to refresh."
        }
    }
}

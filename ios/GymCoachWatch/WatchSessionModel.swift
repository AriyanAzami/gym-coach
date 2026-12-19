import Foundation
import GymCoachCore
import Observation
import WatchKit

struct WatchRestState: Equatable {
    let exerciseName: String
    let nextPrompt: String
    let totalSeconds: Int
    let endsAt: Date
    let advanceToPage: Int?
}

/// Active guided session state on Apple Watch: tracks current exercise page,
/// Digital Crown rep adjustments, completed sets with client UUIDs, and the
/// automatic rest timer with haptics.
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

    @ObservationIgnored private let onFinished: @MainActor (WatchSessionSummary) -> Void
    @ObservationIgnored private var restTask: Task<Void, Never>?

    init(
        plan: PlanSummary,
        startedAt: Date = Date(),
        workoutManager: WatchWorkoutManager,
        onFinished: @escaping @MainActor (WatchSessionSummary) -> Void
    ) {
        self.plan = plan
        self.startedAt = startedAt
        self.workoutManager = workoutManager
        self.onFinished = onFinished
        var initialReps: [Int: Double] = [:]
        for slot in plan.slots {
            initialReps[slot.position] = Double(max(1, slot.resolvedTargetReps))
        }
        self.repsByPosition = initialReps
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

    /// Logs one set for `slot` using the current Crown-adjusted rep count and
    /// automatically starts the slot's rest countdown (when configured).
    func completeSet(for slot: PlanSlot, pageIndex: Int) {
        let setNumber = completedCount(for: slot) + 1
        let reps = max(1, Int(repsValue(for: slot).rounded()))
        let completed = WatchCompletedSet(
            id: RowID.make(),
            slotPosition: slot.position,
            slotID: slot.slotID,
            exerciseID: slot.exerciseID,
            exerciseName: slot.exerciseName,
            setNumber: setNumber,
            weight: slot.targetLoad,
            unit: slot.targetUnit,
            reps: reps,
            partial: false,
            completedAt: Date()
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

    func finishWorkout() async {
        guard !isFinishing else { return }
        isFinishing = true
        cancelRest()
        let endedAt = Date()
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
            workout: workoutSummary
        )
        onFinished(summary)
    }

    private func startRest(seconds: Int, exerciseName: String, nextPrompt: String, advanceToPage: Int?) {
        cancelRest()
        let endsAt = Date().addingTimeInterval(TimeInterval(seconds))
        activeRest = WatchRestState(
            exerciseName: exerciseName,
            nextPrompt: nextPrompt,
            totalSeconds: seconds,
            endsAt: endsAt,
            advanceToPage: advanceToPage
        )
        WKInterfaceDevice.current().play(.start)

        restTask = Task { [weak self] in
            if seconds > 10 {
                let untilWarning = max(0, endsAt.addingTimeInterval(-10).timeIntervalSinceNow)
                if untilWarning > 0 {
                    try? await Task.sleep(for: .seconds(untilWarning))
                }
                guard !Task.isCancelled else { return }
                WKInterfaceDevice.current().play(.notification)
            }

            let remaining = max(0, endsAt.timeIntervalSinceNow)
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled else { return }
            self?.restDidFinish()
        }
    }

    private func restDidFinish() {
        let nextPage = activeRest?.advanceToPage
        activeRest = nil
        restTask = nil
        WKInterfaceDevice.current().play(.success)
        if let nextPage {
            currentPage = nextPage
        }
    }

    private func cancelRest() {
        restTask?.cancel()
        restTask = nil
        activeRest = nil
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
        case summary(WatchSessionSummary, sentToPhone: Bool, savedToHealth: Bool)
    }

    private(set) var plan: PlanSummary?
    private(set) var route: Route = .today

    @ObservationIgnored private let planStore: WatchPlanStore
    @ObservationIgnored private let workoutManager: WatchWorkoutManager
    @ObservationIgnored private var connectivity: WatchConnectivityClient?

    init(
        planStore: WatchPlanStore = WatchPlanStore(),
        workoutManager: WatchWorkoutManager = WatchWorkoutManager()
    ) {
        self.planStore = planStore
        self.workoutManager = workoutManager
        self.plan = planStore.load()
        self.connectivity = WatchConnectivityClient { [weak self] incoming in
            self?.receive(plan: incoming)
        }
    }

    func refreshPlan() {
        connectivity?.requestPlan()
    }

    @discardableResult
    func startSession() -> Bool {
        if case .guided = route { return true }
        guard let plan, !plan.slots.isEmpty else {
            refreshPlan()
            return false
        }
        let startedAt = Date()
        let guided = GuidedWorkoutModel(
            plan: plan,
            startedAt: startedAt,
            workoutManager: workoutManager
        ) { [weak self] summary in
            guard let self else { return }
            let sent = self.connectivity?.sendCompletedSession(summary) ?? false
            self.route = .summary(summary, sentToPhone: sent, savedToHealth: self.workoutManager.savedToHealth)
        }
        route = .guided(guided)
        WKInterfaceDevice.current().play(.start)
        Task {
            await workoutManager.start(at: startedAt)
        }
        return true
    }

    func returnToToday() {
        route = .today
        refreshPlan()
    }

    private func receive(plan incoming: PlanSummary) {
        plan = incoming
        planStore.save(incoming)
    }
}

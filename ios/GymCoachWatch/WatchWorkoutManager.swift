import Foundation
import GymCoachCore
import HealthKit
import Observation

/// Manages the live `HKWorkoutSession` and `HKLiveWorkoutBuilder` for a
/// traditional strength training workout on Apple Watch. Serializes start and
/// finish so an in-flight start is never orphaned or overwritten, waits for
/// `.ended` before ending collection, and degrades cleanly when HealthKit is
/// unavailable or denied.
@MainActor
@Observable
final class WatchWorkoutManager {
    private(set) var heartRate: Double?
    private(set) var averageHeartRate: Double?
    private(set) var peakHeartRate: Double?
    private(set) var activeCalories: Double?
    private(set) var basalCalories: Double?
    private(set) var isRecordingHealthWorkout = false
    private(set) var savedToHealth = false

    @ObservationIgnored private let healthStore = HKHealthStore()
    @ObservationIgnored private var session: HKWorkoutSession?
    @ObservationIgnored private var builder: HKLiveWorkoutBuilder?
    @ObservationIgnored private var delegateBridge: WorkoutDelegateBridge?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var activeRunID: UUID?
    @ObservationIgnored private var sessionDidEnd = false
    @ObservationIgnored private var endedWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var finishRequested = false
    @ObservationIgnored private var startGeneration = 0

    /// Starts HealthKit workout recording in a tracked task stored synchronously
    /// on the MainActor, so a subsequent `finish(at:)` always waits for it.
    func beginStart(at startDate: Date = Date()) {
        startGeneration += 1
        let generation = startGeneration
        finishRequested = false
        let priorStart = startTask

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            if let priorStart {
                await priorStart.value
            }
            guard self.startGeneration == generation else { return }
            if self.session != nil {
                await self.discardCurrentSession()
            }
            self.resetMetrics()
            self.startedAt = startDate
            guard !self.finishRequested, self.startGeneration == generation else { return }
            await self.performStart(at: startDate, generation: generation)
        }
        startTask = task
    }

    func start(at startDate: Date = Date()) async {
        beginStart(at: startDate)
        if let task = startTask {
            await task.value
        }
    }

    func finish(at endDate: Date = Date()) async -> WorkoutSummary {
        finishRequested = true
        if let pendingStart = startTask {
            await pendingStart.value
            if startTask == pendingStart {
                startTask = nil
            }
        }

        let start = startedAt ?? endDate
        let durationMinutes = max(0, endDate.timeIntervalSince(start) / 60)

        if let session, let builder {
            await endSessionAndWait(session)
            do {
                try await builder.endCollection(at: endDate)
                _ = try await builder.finishWorkout()
                savedToHealth = true
            } catch {
                savedToHealth = false
            }
            clearSessionState()
        } else {
            isRecordingHealthWorkout = false
        }

        let totalCalories: Double?
        if let active = activeCalories, let basal = basalCalories {
            totalCalories = active + basal
        } else {
            totalCalories = nil
        }

        return WorkoutSummary(
            durationMin: durationMinutes,
            activeCalories: activeCalories,
            totalCalories: totalCalories,
            avgHR: averageHeartRate ?? heartRate,
            peakHR: peakHeartRate
        )
    }

    private func performStart(at startDate: Date, generation: Int) async {
        guard HKHealthStore.isHealthDataAvailable() else { return }

        let shareTypes: Set<HKSampleType> = [HKObjectType.workoutType()]
        let readTypes: Set<HKObjectType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.basalEnergyBurned),
        ]

        do {
            try await healthStore.requestAuthorization(toShare: shareTypes, read: readTypes)
            guard !finishRequested, startGeneration == generation else { return }

            let configuration = HKWorkoutConfiguration()
            configuration.activityType = .traditionalStrengthTraining
            configuration.locationType = .indoor

            let workoutSession = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
            let workoutBuilder = workoutSession.associatedWorkoutBuilder()
            workoutBuilder.dataSource = HKLiveWorkoutDataSource(
                healthStore: healthStore,
                workoutConfiguration: configuration
            )

            let runID = UUID()
            let bridge = WorkoutDelegateBridge(
                runID: runID,
                onSample: { [weak self] id, sample in
                    Task { @MainActor [weak self] in
                        self?.apply(sample, for: id)
                    }
                },
                onStateChange: { [weak self] id, didEnd in
                    Task { @MainActor [weak self] in
                        self?.handleSessionStateChange(didEnd: didEnd, for: id)
                    }
                },
                onFailure: { [weak self] id in
                    Task { @MainActor [weak self] in
                        self?.handleSessionFailure(for: id)
                    }
                }
            )
            workoutSession.delegate = bridge
            workoutBuilder.delegate = bridge

            activeRunID = runID
            sessionDidEnd = false
            session = workoutSession
            builder = workoutBuilder
            delegateBridge = bridge

            workoutSession.startActivity(with: startDate)
            try await workoutBuilder.beginCollection(at: startDate)
            if activeRunID == runID {
                isRecordingHealthWorkout = !sessionDidEnd
            }
        } catch {
            if session != nil {
                await discardCurrentSession()
            } else {
                clearSessionState()
            }
        }
    }

    private func endSessionAndWait(_ workoutSession: HKWorkoutSession) async {
        if workoutSession.state == .ended || sessionDidEnd {
            return
        }

        let waiterID = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if workoutSession.state == .ended || sessionDidEnd {
                continuation.resume()
                return
            }
            endedWaiters.append((id: waiterID, continuation: continuation))
            workoutSession.end()

            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.resumeWaiter(id: waiterID)
            }
        }
    }

    private func discardCurrentSession() async {
        if let session {
            await endSessionAndWait(session)
        }
        builder?.discardWorkout()
        clearSessionState()
    }

    private func clearSessionState() {
        resumeAllWaiters()
        isRecordingHealthWorkout = false
        sessionDidEnd = false
        activeRunID = nil
        session = nil
        builder = nil
        delegateBridge = nil
    }

    private func handleSessionStateChange(didEnd: Bool, for runID: UUID) {
        guard runID == activeRunID else { return }
        if didEnd {
            sessionDidEnd = true
            isRecordingHealthWorkout = false
            resumeAllWaiters()
        }
    }

    private func handleSessionFailure(for runID: UUID) {
        guard runID == activeRunID else { return }
        sessionDidEnd = true
        isRecordingHealthWorkout = false
        resumeAllWaiters()
    }

    private func resumeAllWaiters() {
        let waiters = endedWaiters
        endedWaiters.removeAll()
        for waiter in waiters {
            waiter.continuation.resume()
        }
    }

    private func resumeWaiter(id: UUID) {
        guard let index = endedWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = endedWaiters.remove(at: index)
        waiter.continuation.resume()
    }

    private func resetMetrics() {
        heartRate = nil
        averageHeartRate = nil
        peakHeartRate = nil
        activeCalories = nil
        basalCalories = nil
        isRecordingHealthWorkout = false
        savedToHealth = false
    }

    private func apply(_ sample: LiveMetricsSample, for runID: UUID) {
        guard runID == activeRunID else { return }
        if let hr = sample.heartRate { heartRate = hr }
        if let avg = sample.averageHeartRate { averageHeartRate = avg }
        if let peak = sample.peakHeartRate { peakHeartRate = peak }
        if let active = sample.activeCalories { activeCalories = active }
        if let basal = sample.basalCalories { basalCalories = basal }
    }
}

private struct LiveMetricsSample: Sendable {
    var heartRate: Double?
    var averageHeartRate: Double?
    var peakHeartRate: Double?
    var activeCalories: Double?
    var basalCalories: Double?
}

private final class WorkoutDelegateBridge: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate, @unchecked Sendable {
    private let runID: UUID
    private let onSample: @Sendable (UUID, LiveMetricsSample) -> Void
    private let onStateChange: @Sendable (UUID, Bool) -> Void
    private let onFailure: @Sendable (UUID) -> Void

    init(
        runID: UUID,
        onSample: @escaping @Sendable (UUID, LiveMetricsSample) -> Void,
        onStateChange: @escaping @Sendable (UUID, Bool) -> Void,
        onFailure: @escaping @Sendable (UUID) -> Void
    ) {
        self.runID = runID
        self.onSample = onSample
        self.onStateChange = onStateChange
        self.onFailure = onFailure
    }

    func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        onStateChange(runID, toState == .ended)
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        onFailure(runID)
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        var sample = LiveMetricsSample()
        let bpmUnit = HKUnit.count().unitDivided(by: .minute())
        let kcalUnit = HKUnit.kilocalorie()

        for type in collectedTypes {
            guard let quantityType = type as? HKQuantityType,
                  let stats = workoutBuilder.statistics(for: quantityType) else { continue }
            switch quantityType {
            case HKQuantityType(.heartRate):
                sample.heartRate = stats.mostRecentQuantity()?.doubleValue(for: bpmUnit)
                sample.averageHeartRate = stats.averageQuantity()?.doubleValue(for: bpmUnit)
                sample.peakHeartRate = stats.maximumQuantity()?.doubleValue(for: bpmUnit)
            case HKQuantityType(.activeEnergyBurned):
                sample.activeCalories = stats.sumQuantity()?.doubleValue(for: kcalUnit)
            case HKQuantityType(.basalEnergyBurned):
                sample.basalCalories = stats.sumQuantity()?.doubleValue(for: kcalUnit)
            default:
                break
            }
        }
        onSample(runID, sample)
    }
}

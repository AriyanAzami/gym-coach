import Foundation
import GymCoachCore
import HealthKit
import Observation

/// Manages the live `HKWorkoutSession` and `HKLiveWorkoutBuilder` for a
/// traditional strength training workout on Apple Watch. Degrades cleanly when
/// HealthKit is unavailable or denied so guided logging still completes.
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

    func start(at startDate: Date = Date()) async {
        resetMetrics()
        startedAt = startDate

        guard HKHealthStore.isHealthDataAvailable() else { return }

        let shareTypes: Set<HKSampleType> = [HKObjectType.workoutType()]
        let readTypes: Set<HKObjectType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.basalEnergyBurned),
        ]

        do {
            try await healthStore.requestAuthorization(toShare: shareTypes, read: readTypes)
            let configuration = HKWorkoutConfiguration()
            configuration.activityType = .traditionalStrengthTraining
            configuration.locationType = .indoor

            let workoutSession = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
            let workoutBuilder = workoutSession.associatedWorkoutBuilder()
            workoutBuilder.dataSource = HKLiveWorkoutDataSource(
                healthStore: healthStore,
                workoutConfiguration: configuration
            )

            let bridge = WorkoutDelegateBridge { [weak self] sample in
                Task { @MainActor [weak self] in
                    self?.apply(sample)
                }
            }
            workoutSession.delegate = bridge
            workoutBuilder.delegate = bridge

            session = workoutSession
            builder = workoutBuilder
            delegateBridge = bridge

            workoutSession.startActivity(with: startDate)
            try await workoutBuilder.beginCollection(at: startDate)
            isRecordingHealthWorkout = true
        } catch {
            session = nil
            builder = nil
            delegateBridge = nil
            isRecordingHealthWorkout = false
        }
    }

    func finish(at endDate: Date = Date()) async -> WorkoutSummary {
        let start = startedAt ?? endDate
        let durationMinutes = max(0, endDate.timeIntervalSince(start) / 60)

        if let session, let builder {
            session.end()
            do {
                try await builder.endCollection(at: endDate)
                _ = try await builder.finishWorkout()
                savedToHealth = true
            } catch {
                savedToHealth = false
            }
        }

        isRecordingHealthWorkout = false
        session = nil
        builder = nil
        delegateBridge = nil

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

    private func resetMetrics() {
        heartRate = nil
        averageHeartRate = nil
        peakHeartRate = nil
        activeCalories = nil
        basalCalories = nil
        isRecordingHealthWorkout = false
        savedToHealth = false
    }

    private func apply(_ sample: LiveMetricsSample) {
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
    private let onSample: @Sendable (LiveMetricsSample) -> Void

    init(onSample: @escaping @Sendable (LiveMetricsSample) -> Void) {
        self.onSample = onSample
    }

    func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {}

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {}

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
        onSample(sample)
    }
}

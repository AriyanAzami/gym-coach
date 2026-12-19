import Foundation
import GymCoachCore
import HealthKit

struct BodyMassReading: Hashable, Sendable {
    let recordedAt: Date
    let kilograms: Double
}

struct HeartRateReading: Hashable, Sendable {
    let date: Date
    let bpm: Double
}

struct StrengthWorkout: Hashable, Sendable {
    let start: Date
    let end: Date
    /// Excludes pauses, as HealthKit reports it.
    let duration: TimeInterval
    let activeKilocalories: Double?
    let basalKilocalories: Double?
    let heartRates: [HeartRateReading]
    let effortScore: Double?

    /// Zones are left empty: the rules document defines no heart-rate zone
    /// boundaries, and inventing them here would be a coaching number in Swift.
    var summary: WorkoutSummary {
        let bpm = heartRates.map(\.bpm).filter { $0 > 0 }
        let total = activeKilocalories.flatMap { active in basalKilocalories.map { active + $0 } }
        return WorkoutSummary(
            durationMin: duration / 60,
            activeCalories: activeKilocalories,
            totalCalories: total,
            avgHR: bpm.isEmpty ? nil : bpm.reduce(0, +) / Double(bpm.count),
            peakHR: bpm.max(),
            effort1to10: effortScore
        )
    }
}

/// A read-only workout entry from Apple Health (strength or any other activity)
/// shown in Workout History.
struct HealthWorkout: Identifiable, Hashable, Sendable {
    let id: UUID
    let activityName: String
    let symbolName: String
    let isStrength: Bool
    let start: Date
    let end: Date
    /// Excludes pauses, as HealthKit reports it.
    let duration: TimeInterval
    let activeKilocalories: Double?
    let basalKilocalories: Double?
    let avgHeartRate: Double?
    let maxHeartRate: Double?
    let sourceDevice: String?
}

enum HealthWorkoutActivity {
    static func describe(_ type: HKWorkoutActivityType) -> (name: String, symbol: String, isStrength: Bool) {
        switch type {
        case .traditionalStrengthTraining:
            return ("Traditional Strength", "figure.strengthtraining.traditional", true)
        case .functionalStrengthTraining:
            return ("Functional Strength", "figure.strengthtraining.functional", true)
        case .running:
            return ("Running", "figure.run", false)
        case .cycling:
            return ("Cycling", "figure.outdoor.cycle", false)
        case .walking:
            return ("Walking", "figure.walk", false)
        case .hiking:
            return ("Hiking", "figure.hiking", false)
        case .highIntensityIntervalTraining:
            return ("HIIT", "figure.highintensity.intervaltraining", false)
        case .coreTraining:
            return ("Core Training", "figure.core.training", false)
        case .rowing:
            return ("Rowing", "figure.rower", false)
        case .swimming:
            return ("Swimming", "figure.pool.swim", false)
        case .yoga:
            return ("Yoga", "figure.yoga", false)
        case .pilates:
            return ("Pilates", "figure.pilates", false)
        case .elliptical:
            return ("Elliptical", "figure.elliptical", false)
        case .stairClimbing:
            return ("Stair Climbing", "figure.stair.stepper", false)
        case .mixedCardio:
            return ("Mixed Cardio", "figure.mixed.cardio", false)
        case .crossTraining:
            return ("Cross Training", "figure.cross.training", false)
        default:
            return ("Workout", "figure.mixed.cardio", false)
        }
    }
}

protocol HealthSource: Sendable {
    var isAvailable: Bool { get }
    func requestAuthorization() async throws
    func preferredWeightUnit() async throws -> WeightUnit
    func bodyMass(from start: Date, to end: Date) async throws -> [BodyMassReading]
    /// The most recent strength workout that ends at or after `since`.
    func latestStrengthWorkout(since: Date) async throws -> StrengthWorkout?
    /// Strength workouts overlapping `[start, end]`, newest first.
    func strengthWorkouts(from start: Date, to end: Date) async throws -> [StrengthWorkout]
    /// All workouts (strength and other activities) overlapping `[start, end]`, newest first.
    func workouts(from start: Date, to end: Date) async throws -> [HealthWorkout]
    /// Heart-rate samples recorded during `[start, end]`, oldest first.
    func heartRates(from start: Date, to end: Date) async throws -> [HeartRateReading]
}

extension HealthSource {
    func strengthWorkouts(from start: Date, to end: Date) async throws -> [StrengthWorkout] {
        guard let latest = try await latestStrengthWorkout(since: start),
              latest.start <= end else { return [] }
        return [latest]
    }

    func workouts(from start: Date, to end: Date) async throws -> [HealthWorkout] {
        []
    }

    func heartRates(from start: Date, to end: Date) async throws -> [HeartRateReading] {
        []
    }
}

/// HKHealthStore is documented as safe to use from any thread, and it and the
/// unit are the only state, both immutable; that is what makes the unchecked
/// conformance safe.
final class HealthKitSource: HealthSource, @unchecked Sendable {
    private let store = HKHealthStore()
    private let bpmUnit = HKUnit.count().unitDivided(by: .minute())

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func requestAuthorization() async throws {
        let read: Set<HKObjectType> = [
            HKQuantityType(.bodyMass),
            HKObjectType.workoutType(),
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.basalEnergyBurned),
            HKQuantityType(.workoutEffortScore),
        ]
        try await store.requestAuthorization(toShare: [], read: read)
    }

    func preferredWeightUnit() async throws -> WeightUnit {
        let type = HKQuantityType(.bodyMass)
        let units = try await store.preferredUnits(for: [type])
        return units[type] == HKUnit.pound() ? .lb : .kg
    }

    func bodyMass(from start: Date, to end: Date) async throws -> [BodyMassReading] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(
                type: HKQuantityType(.bodyMass),
                predicate: HKQuery.predicateForSamples(withStart: start, end: end, options: [])
            )],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        let kilograms = HKUnit.gramUnit(with: .kilo)
        return try await descriptor.result(for: store).map {
            BodyMassReading(recordedAt: $0.startDate, kilograms: $0.quantity.doubleValue(for: kilograms))
        }
    }

    func latestStrengthWorkout(since: Date) async throws -> StrengthWorkout? {
        let strength = Self.strengthPredicate
        let recent = HKQuery.predicateForSamples(withStart: since, end: nil, options: [])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(NSCompoundPredicate(andPredicateWithSubpredicates: [recent, strength]))],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)],
            limit: 1
        )
        guard let workout = try await descriptor.result(for: store).first else { return nil }
        return try await buildWorkout(workout)
    }

    func strengthWorkouts(from start: Date, to end: Date) async throws -> [StrengthWorkout] {
        let strength = Self.strengthPredicate
        let window = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(NSCompoundPredicate(andPredicateWithSubpredicates: [window, strength]))],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)],
            limit: 10
        )
        let workouts = try await descriptor.result(for: store)
        var built: [StrengthWorkout] = []
        built.reserveCapacity(workouts.count)
        for workout in workouts {
            built.append(try await buildWorkout(workout))
        }
        return built
    }

    func workouts(from start: Date, to end: Date) async throws -> [HealthWorkout] {
        let window = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(window)],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)],
            limit: 200
        )
        let kcal = HKUnit.kilocalorie()
        return try await descriptor.result(for: store).map { workout in
            let info = HealthWorkoutActivity.describe(workout.workoutActivityType)
            let active = workout.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: kcal)
            let basal = workout.statistics(for: HKQuantityType(.basalEnergyBurned))?.sumQuantity()?.doubleValue(for: kcal)
            let hrStats = workout.statistics(for: HKQuantityType(.heartRate))
            let avgHR = hrStats?.averageQuantity()?.doubleValue(for: bpmUnit)
            let maxHR = hrStats?.maximumQuantity()?.doubleValue(for: bpmUnit)
            let deviceName = workout.device?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceName = workout.sourceRevision.source.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceDevice = (deviceName?.isEmpty == false ? deviceName : nil)
                ?? (sourceName.isEmpty ? nil : sourceName)
            return HealthWorkout(
                id: workout.uuid,
                activityName: info.name,
                symbolName: info.symbol,
                isStrength: info.isStrength,
                start: workout.startDate,
                end: workout.endDate,
                duration: workout.duration,
                activeKilocalories: active,
                basalKilocalories: basal,
                avgHeartRate: avgHR,
                maxHeartRate: maxHR,
                sourceDevice: sourceDevice
            )
        }
    }

    func heartRates(from start: Date, to end: Date) async throws -> [HeartRateReading] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(
                type: HKQuantityType(.heartRate),
                predicate: HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
            )],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        return try await descriptor.result(for: store).map {
            HeartRateReading(date: $0.startDate, bpm: $0.quantity.doubleValue(for: bpmUnit))
        }
    }

    private static var strengthPredicate: NSPredicate {
        NSCompoundPredicate(orPredicateWithSubpredicates: [
            HKQuery.predicateForWorkouts(with: .traditionalStrengthTraining),
            HKQuery.predicateForWorkouts(with: .functionalStrengthTraining),
        ])
    }

    private func buildWorkout(_ workout: HKWorkout) async throws -> StrengthWorkout {
        let kcal = HKUnit.kilocalorie()
        let active = workout.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: kcal)
        let basal = workout.statistics(for: HKQuantityType(.basalEnergyBurned))?.sumQuantity()?.doubleValue(for: kcal)
        let beats = try await heartRates(during: workout)
        let effort = await effortScore(for: workout)

        return StrengthWorkout(
            start: workout.startDate,
            end: workout.endDate,
            duration: workout.duration,
            activeKilocalories: active,
            basalKilocalories: basal,
            heartRates: beats,
            effortScore: effort
        )
    }

    private func heartRates(during workout: HKWorkout) async throws -> [HeartRateReading] {
        try await heartRates(from: workout.startDate, to: workout.endDate)
    }

    /// Only a rating related to this workout: one that merely falls inside its
    /// interval may belong to another activity.
    private func effortScore(for workout: HKWorkout) async -> Double? {
        let related = HKQuery.predicateForWorkoutEffortSamplesRelated(workout: workout, activity: nil)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.workoutEffortScore), predicate: related)],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)],
            limit: 1
        )
        let sample = try? await descriptor.result(for: store).first
        return sample?.quantity.doubleValue(for: .appleEffortScore())
    }
}

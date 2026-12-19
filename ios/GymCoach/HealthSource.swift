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

protocol HealthSource: Sendable {
    var isAvailable: Bool { get }
    func requestAuthorization() async throws
    func preferredWeightUnit() async throws -> WeightUnit
    func bodyMass(from start: Date, to end: Date) async throws -> [BodyMassReading]
    /// The most recent strength workout that ends at or after `since`.
    func latestStrengthWorkout(since: Date) async throws -> StrengthWorkout?
    /// Strength workouts overlapping `[start, end]`, newest first.
    func strengthWorkouts(from start: Date, to end: Date) async throws -> [StrengthWorkout]
}

extension HealthSource {
    func strengthWorkouts(from start: Date, to end: Date) async throws -> [StrengthWorkout] {
        guard let latest = try await latestStrengthWorkout(since: start),
              latest.start <= end else { return [] }
        return [latest]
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
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(
                type: HKQuantityType(.heartRate),
                predicate: HKQuery.predicateForSamples(withStart: workout.startDate, end: workout.endDate, options: .strictStartDate)
            )],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        return try await descriptor.result(for: store).map {
            HeartRateReading(date: $0.startDate, bpm: $0.quantity.doubleValue(for: bpmUnit))
        }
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

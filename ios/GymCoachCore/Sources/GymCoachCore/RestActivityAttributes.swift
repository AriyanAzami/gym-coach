import Foundation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

/// Shared attributes for the rest timer Live Activity and Dynamic Island.
/// Lives in `GymCoachCore` so the iPhone app and `GymCoachWidgets` compile one
/// definition without an App Group.
public struct RestActivityAttributes: Codable, Hashable, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var exerciseName: String
        public var setNumber: Int
        public var totalSets: Int
        public var nextWeight: Double?
        public var nextUnit: WeightUnit?
        public var nextReps: Int?
        public var perHand: Bool
        public var startedAt: Date
        public var endsAt: Date

        public init(
            exerciseName: String,
            setNumber: Int,
            totalSets: Int,
            nextWeight: Double?,
            nextUnit: WeightUnit?,
            nextReps: Int?,
            perHand: Bool = false,
            startedAt: Date,
            endsAt: Date
        ) {
            self.exerciseName = exerciseName
            self.setNumber = setNumber
            self.totalSets = totalSets
            self.nextWeight = nextWeight
            self.nextUnit = nextUnit
            self.nextReps = nextReps
            self.perHand = perHand
            self.startedAt = startedAt
            self.endsAt = endsAt
        }

        /// Safe interval for `Text(timerInterval:countsDown:)`, never inverted.
        public var timerInterval: ClosedRange<Date> {
            startedAt...max(startedAt, endsAt)
        }

        public var setProgressText: String? {
            guard setNumber > 0, totalSets > 0 else { return nil }
            return "Set \(setNumber) of \(totalSets)"
        }

        public var compactSetText: String? {
            guard setNumber > 0, totalSets > 0 else { return nil }
            return "\(setNumber)/\(totalSets)"
        }

        public var nextTargetText: String? {
            let weightText: String? = nextWeight.map { value in
                let formatted = value.formatted(.number.precision(.fractionLength(0...2)))
                if let nextUnit {
                    return "\(formatted) \(nextUnit.rawValue)"
                }
                return formatted
            }
            let repsText: String? = nextReps.flatMap { $0 > 0 ? "\($0)" : nil }
            switch (weightText, repsText) {
            case let (load?, reps?):
                return "\(load) × \(reps)"
            case let (load?, nil):
                return load
            case let (nil, reps?):
                return "\(reps) reps"
            case (nil, nil):
                return nil
            }
        }
    }

    public var sessionID: String

    public init(sessionID: String) {
        self.sessionID = sessionID
    }
}

#if canImport(ActivityKit) && os(iOS)
extension RestActivityAttributes: ActivityAttributes {}
#endif

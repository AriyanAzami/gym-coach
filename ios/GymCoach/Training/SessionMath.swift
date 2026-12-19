import Foundation
import GymCoachCore

enum SessionOutcome {
    /// Port of `statusFor` in screens-workout.js.
    static func status(of detail: SessionDetail, slots: [CoachEngine.Slot], rules: JSONValue?, engine: CoachEngine) throws -> String {
        let done = detail.sets.filter(\.done)
        if done.isEmpty { return "skipped" }
        let logged = Set(done.map(\.sessionExerciseID))
        let withSlots = detail.exercises.filter { $0.slotID != nil }

        if withSlots.isEmpty {
            let wanted = detail.exercises.filter { !$0.isSkipped }
            return wanted.allSatisfy { logged.contains($0.id) } ? "done" : "partial"
        }

        let positionOf = Dictionary(slots.map { ($0.id, $0.position) }, uniquingKeysWith: { first, _ in first })
        let dayID = slots.first { $0.id == withSlots[0].slotID }?.dayId
        let daySlots = slots.filter { $0.dayId == dayID }
        let positions = withSlots
            .filter { logged.contains($0.id) }
            .compactMap { $0.slotID.flatMap { positionOf[$0] } }

        if positions.count == daySlots.count && !daySlots.isEmpty { return "done" }
        let complete = try engine.sessionComplete(slotCount: daySlots.count, loggedSlotPositions: positions, rules: rules ?? .null)
        return complete ? "done" : "partial"
    }
}

/// The `lift_state` row an exercise will have once this session counts, worked
/// out the way the `lift_exposures` and `lift_state` views do, so "Next time"
/// can ask `nextTarget` before the server has the sets.
enum LiftStateProjection {
    static func after(
        sets: [SetRecord],
        date: LocalDate,
        exerciseID: String,
        previous: CoachEngine.LiftState?,
        repMin: Int?
    ) -> CoachEngine.LiftState? {
        let done = sets.filter(\.done).sorted { $0.setNo < $1.setNo }
        guard !done.isEmpty else { return nil }

        let weight = done.compactMap(\.weight).max()
        let fullSets = done.filter { !$0.partial }
        let fullReps: [Int?] = fullSets.map(\.reps)
        let previousWeight = previous?.lastWeight

        let sameWeight = previousWeight != nil && weight == previousWeight
        let sameBoth = sameWeight && fullReps == (previous?.lastFullReps ?? [])

        let lowest = fullReps.compactMap { $0 }.min()
        let previousLowest = (previous?.lastFullReps ?? []).compactMap { $0 }.min()
        let underFloor = lowest.map { low in repMin.map { low < $0 } ?? false } ?? false
        let climbing = lowest.map { low in previousLowest.map { low > $0 } ?? false } ?? false
        let belowFloor = underFloor && !climbing

        var state = previous ?? CoachEngine.LiftState(exerciseId: exerciseID)
        state.lastWeight = weight
        state.lastUnit = done.compactMap(\.unit).first
        state.lastReps = done.map(\.reps)
        state.lastFullReps = fullReps
        state.lastSets = fullSets.count
        state.lastDate = date
        state.stallCount = sameBoth ? (previous?.stallCount ?? 0) + 1 : 0
        state.floorMissCount = belowFloor ? (sameWeight ? (previous?.floorMissCount ?? 0) : 0) + 1 : 0
        if let weight, let previousWeight {
            state.lastWeightDelta = weight - previousWeight
        } else {
            state.lastWeightDelta = nil
        }
        return state
    }
}

/// Matches a session being finished against HealthKit strength workouts from
/// that day so finishing an old session or training twice in one day never
/// silently imports the wrong Apple Watch workout.
enum WorkoutMatch: Equatable, Sendable {
    case none
    case matched(StrengthWorkout)
    case ambiguous([StrengthWorkout])

    private static let overlapSlack: TimeInterval = 15 * 60
    private static let oldSessionWindow: TimeInterval = 4 * 3600

    static func match(
        session: SessionRecord,
        workouts: [StrengthWorkout],
        now: Date,
        timeZone: TimeZone
    ) -> WorkoutMatch {
        let sameDay = workouts.filter { workout in
            LocalDate(workout.start, timeZone: timeZone) == session.date
                || LocalDate(workout.end, timeZone: timeZone) == session.date
        }
        guard !sameDay.isEmpty else { return .none }

        if let createdAt = Timestamp.parse(session.createdAt) {
            let today = LocalDate(now, timeZone: timeZone)
            let windowEnd: Date
            if session.date == today {
                windowEnd = max(createdAt, now)
            } else {
                windowEnd = createdAt.addingTimeInterval(oldSessionWindow)
            }
            let overlapping = sameDay.filter { workout in
                workout.end >= createdAt.addingTimeInterval(-overlapSlack)
                    && workout.start <= windowEnd.addingTimeInterval(overlapSlack)
            }
            if overlapping.count == 1 { return .matched(overlapping[0]) }
            if overlapping.count > 1 { return .ambiguous(overlapping) }
            return .ambiguous(sameDay)
        }

        if sameDay.count == 1 { return .matched(sameDay[0]) }
        return .ambiguous(sameDay)
    }
}

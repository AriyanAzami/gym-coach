import Foundation
import GymCoachCore

// Inputs mirror the database columns engine.js reads, so they also decode
// straight from PostgREST rows. Outputs mirror the objects engine.js returns.

extension CoachEngine {
    enum LoadMode: String, Codable, Hashable, Sendable {
        case total
        case perHand = "per_hand"
    }

    struct Exercise: Codable, Hashable, Sendable {
        var id: String
        var name: String
        var equipment: String?
        var primaryMuscle: String?
        var secondaryMuscles: [String] = []
        var loadMode: LoadMode = .total
        var increment: Double?
        var unit: WeightUnit?
        var cues: String? = nil
        var flag: String?

        enum CodingKeys: String, CodingKey {
            case id, name, equipment, increment, unit, cues, flag
            case primaryMuscle = "primary_muscle"
            case secondaryMuscles = "secondary_muscles"
            case loadMode = "load_mode"
        }
    }

    struct Day: Codable, Hashable, Sendable {
        var id: String
        var dayIndex: Int?
        var name: String?
        var warmupNote: String?

        enum CodingKeys: String, CodingKey {
            case id, name
            case dayIndex = "day_index"
            case warmupNote = "warmup_note"
        }
    }

    struct Slot: Codable, Hashable, Sendable {
        var id: String
        var dayId: String
        var position: Int
        var exerciseId: String
        var sets: Int
        var repMin: Int
        var repMax: Int
        var restS: Int?
        var nonNegotiable = false
        var cutOrder: Int?
        var notes: String?

        enum CodingKeys: String, CodingKey {
            case id, position, sets, notes
            case dayId = "day_id"
            case exerciseId = "exercise_id"
            case repMin = "rep_min"
            case repMax = "rep_max"
            case restS = "rest_s"
            case nonNegotiable = "non_negotiable"
            case cutOrder = "cut_order"
        }
    }

    /// A `lift_state` view row. Reps arrays hold null for a set that was not a
    /// full set.
    struct LiftState: Codable, Hashable, Sendable {
        var exerciseId: String
        var primaryMuscle: String?
        var equipment: String?
        var loadMode: LoadMode?
        var lastWeight: Double?
        var lastUnit: WeightUnit?
        var lastReps: [Int?]?
        var lastFullReps: [Int?]?
        var lastSets: Int?
        var lastDate: LocalDate?
        var stallCount: Int?
        var floorMissCount: Int?
        var lastWeightDelta: Double?
        var active: Bool?

        enum CodingKeys: String, CodingKey {
            case equipment, active
            case exerciseId = "exercise_id"
            case primaryMuscle = "primary_muscle"
            case loadMode = "load_mode"
            case lastWeight = "last_weight"
            case lastUnit = "last_unit"
            case lastReps = "last_reps"
            case lastFullReps = "last_full_reps"
            case lastSets = "last_sets"
            case lastDate = "last_date"
            case stallCount = "stall_count"
            case floorMissCount = "floor_miss_count"
            case lastWeightDelta = "last_weight_delta"
        }
    }

    struct Session: Codable, Hashable, Sendable {
        var date: LocalDate
        var kind: String
        var status: String
        var effort: Int?

        enum CodingKeys: String, CodingKey {
            case date, kind, status
            case effort = "effort_1_10"
        }
    }

    struct Block: Codable, Hashable, Sendable {
        var id: String
        var startsOn: LocalDate?
        var createdAt: String?

        enum CodingKeys: String, CodingKey {
            case id
            case startsOn = "starts_on"
            case createdAt = "created_at"
        }
    }

    /// An `ai_jobs` row, with only the columns the check-in reminder reads.
    struct Job: Codable, Hashable, Sendable {
        var kind: String
        var status: String
        var createdAt: String?
        var finishedAt: String?
        var instructions: String? = nil

        enum CodingKeys: String, CodingKey {
            case kind, status, instructions
            case createdAt = "created_at"
            case finishedAt = "finished_at"
        }
    }

    struct Increment: Codable, Hashable, Sendable {
        var value: Double
        var unit: WeightUnit
    }

    struct Load: Codable, Hashable, Sendable {
        var value: Double?
        var unit: WeightUnit
    }

    struct LastLogged: Codable, Hashable, Sendable {
        var weight: Double?
        var unit: WeightUnit?
        var reps: [Int?]?
        var date: LocalDate?
        var sets: Int?
    }

    /// One exact target for one slot. `label` is the opener, stall or back-off
    /// label from the rules, shown verbatim.
    struct Target: Codable, Hashable, Sendable {
        var exerciseId: String?
        var slotId: String?
        var name: String?
        var sets: Int?
        var reps: Int?
        var weight: Double?
        var unit: WeightUnit
        var perHand: Bool
        var restS: Int?
        var label: String?
        var nonNegotiable: Bool
        var cutOrder: Int?
        var notes: String?
        var flag: String?
        var lastLogged: LastLogged?
    }

    struct PlanFlag: Codable, Hashable, Sendable {
        var exercise: String?
        var flag: String
    }

    struct DayPlan: Codable, Hashable, Sendable {
        var dayId: String?
        var dayIndex: Int?
        var dayName: String?
        var warmupNote: String?
        var flags: [PlanFlag]
        var exercises: [Target]
        var reason: String?
    }

    struct CheckinReminder: Codable, Hashable, Sendable {
        var since: LocalDate
        var days: Int
        var every: Int
    }

    struct DeloadReason: Codable, Hashable, Sendable {
        var code: String
        var text: String
    }

    struct DeloadStatus: Codable, Hashable, Sendable {
        var due: Bool
        var reasons: [DeloadReason]
    }

    /// Logged weekly sets for one muscle against the rules minimum. `target` and
    /// `shortBy` are missing when the rules give that muscle no minimum.
    struct VolumeRow: Codable, Hashable, Sendable {
        var muscle: String
        var sets: Double
        var target: Double?
        var shortBy: Double?
    }

    /// Output of `bodyStatus` in engine.js, evaluated against `rules.nutrition`.
    struct BodyStatus: Codable, Hashable, Sendable {
        var latestKg: Double
        var latestWeekStart: LocalDate
        var rateKgPerWeek: Double?
        var rateWeekStart: LocalDate?
        var bandKgPerWeek: [Double]?
        var verdict: String
        var proteinGPerDay: Int?

        enum CodingKeys: String, CodingKey {
            case verdict
            case latestKg = "latest_kg"
            case latestWeekStart = "latest_week_start"
            case rateKgPerWeek = "rate_kg_per_week"
            case rateWeekStart = "rate_week_start"
            case bandKgPerWeek = "band_kg_per_week"
            case proteinGPerDay = "protein_g_per_day"
        }
    }
}

// The typed surface Today and Log use. Names follow engine.js; `today` is always
// passed in, because the engine never reads the clock.
extension CoachEngine {
    func toUnit(_ value: Double?, from: WeightUnit, to: WeightUnit) throws -> Double? {
        try call("toUnit", value, from, to)
    }

    /// The load step for an exercise. Throws when the rules have no increment for
    /// its equipment, which is a rules gap the owner has to fill.
    func increment(for exercise: Exercise, rules: JSONValue) throws -> Increment {
        try call("incrementFor", exercise, rules)
    }

    /// Adds one increment in the load's own unit.
    func adding(_ increment: Increment, to load: Load) throws -> Load {
        try call("addIncrement", load, increment)
    }

    func rest(for slot: Slot?, exercise: Exercise, rules: JSONValue) throws -> Int? {
        try call("restForSlot", slot, exercise, rules)
    }

    func nextTarget(slot: Slot, exercise: Exercise, state: LiftState?, similar: [LiftState], rules: JSONValue) throws -> Target {
        try call("nextTarget", NextTargetArguments(slot: slot, exercise: exercise, state: state, similar: similar, rules: rules))
    }

    func plan(day: Day?, slots: [Slot], exercises: [Exercise], states: [LiftState], rules: JSONValue) throws -> DayPlan {
        try call("planForDay", PlanArguments(day: day, slots: slots, exercises: exercises, states: states, rules: rules))
    }

    func nextDayIndex(lastCompleteIndex: Int?, dayCount: Int) throws -> Int? {
        try call("nextDayIndex", RotationArguments(lastCompleteIndex: lastCompleteIndex, dayCount: dayCount))
    }

    func sessionComplete(slotCount: Int, loggedSlotPositions: [Int], rules: JSONValue) throws -> Bool {
        try call("sessionComplete", CompletionArguments(slotCount: slotCount, loggedSlotPositions: loggedSlotPositions, rules: rules))
    }

    func checkinDue(jobs: [Job], activeBlock: Block?, rules: JSONValue, today: LocalDate) throws -> CheckinReminder? {
        try call("checkinDue", CheckinArguments(jobs: jobs, activeBlock: activeBlock, rules: rules, today: today))
    }

    func deloadDue(liftState: [LiftState], sessions: [Session], activeBlock: Block?, rules: JSONValue, today: LocalDate) throws -> DeloadStatus {
        try call("deloadDue", DeloadArguments(liftState: liftState, sessions: sessions, activeBlock: activeBlock, rules: rules, today: today))
    }

    /// Whether a deload job was asked for recently. The marker text and the
    /// window live in engine.js, shared with the web app's Today screen.
    func deloadAsked(jobs: [Job], now: Date) throws -> Bool {
        try call("deloadAsked", DeloadAskedArguments(jobs: jobs, now: now.timeIntervalSince1970 * 1000))
    }

    /// Epley estimate rounded to 0.1, nil for a non-positive load or reps.
    func estimatedOneRepMax(load: Double, reps: Int) throws -> Double? {
        try call("estimatedOneRepMax", load, reps)
    }

    func volumeVsTarget(weeklyVolume: [WeeklyVolumeRow], rules: JSONValue) throws -> [VolumeRow] {
        try call("volumeVsTarget", VolumeArguments(weeklyVolume: weeklyVolume, rules: rules))
    }

    func bodyStatus(bodyTrend: [BodyTrendRow], rules: JSONValue) throws -> BodyStatus? {
        try call("bodyStatus", BodyStatusArguments(bodyTrend: bodyTrend, rules: rules))
    }
}

// Property names are the engine's own parameter names. A nil optional is left
// out, which engine.js reads the same as null.
private struct NextTargetArguments: Encodable {
    let slot: CoachEngine.Slot
    let exercise: CoachEngine.Exercise
    let state: CoachEngine.LiftState?
    let similar: [CoachEngine.LiftState]
    let rules: JSONValue
}

private struct PlanArguments: Encodable {
    let day: CoachEngine.Day?
    let slots: [CoachEngine.Slot]
    let exercises: [CoachEngine.Exercise]
    let states: [CoachEngine.LiftState]
    let rules: JSONValue
}

private struct RotationArguments: Encodable {
    let lastCompleteIndex: Int?
    let dayCount: Int
}

private struct CompletionArguments: Encodable {
    let slotCount: Int
    let loggedSlotPositions: [Int]
    let rules: JSONValue
}

private struct DeloadAskedArguments: Encodable {
    let jobs: [CoachEngine.Job]
    let now: Double
}

private struct CheckinArguments: Encodable {
    let jobs: [CoachEngine.Job]
    let activeBlock: CoachEngine.Block?
    let rules: JSONValue
    let today: LocalDate
}

private struct VolumeArguments: Encodable {
    let weeklyVolume: [WeeklyVolumeRow]
    let rules: JSONValue
}

private struct BodyStatusArguments: Encodable {
    let bodyTrend: [BodyTrendRow]
    let rules: JSONValue
}

private struct DeloadArguments: Encodable {
    let liftState: [CoachEngine.LiftState]
    let sessions: [CoachEngine.Session]
    let activeBlock: CoachEngine.Block?
    let rules: JSONValue
    let today: LocalDate
}

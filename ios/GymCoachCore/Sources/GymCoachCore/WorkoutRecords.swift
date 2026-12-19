import Foundation

/// Ids for rows written from the phone. They are made before anything is sent,
/// so a write can be retried and recognised. Lowercase, because Postgres
/// returns a uuid that way and ids are compared as text.
public enum RowID {
    public static func make() -> String {
        UUID().uuidString.lowercased()
    }
}

public struct SessionRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var date: LocalDate
    public var blockID: String?
    public var dayIndex: Int?
    public var kind: String
    public var status: String
    public var durationMin: Int?
    public var calories: Int?
    public var totalCalories: Int?
    public var avgHR: Int?
    public var peakHR: Int?
    public var effort: Int?
    public var hrZones: JSONValue?
    public var pain: String?
    public var notes: String?
    public var createdAt: String?

    public init(
        id: String,
        date: LocalDate,
        blockID: String? = nil,
        dayIndex: Int? = nil,
        kind: String = "training",
        status: String = "planned",
        durationMin: Int? = nil,
        calories: Int? = nil,
        totalCalories: Int? = nil,
        avgHR: Int? = nil,
        peakHR: Int? = nil,
        effort: Int? = nil,
        hrZones: JSONValue? = nil,
        pain: String? = nil,
        notes: String? = nil,
        createdAt: String? = nil
    ) {
        self.id = id
        self.date = date
        self.blockID = blockID
        self.dayIndex = dayIndex
        self.kind = kind
        self.status = status
        self.durationMin = durationMin
        self.calories = calories
        self.totalCalories = totalCalories
        self.avgHR = avgHR
        self.peakHR = peakHR
        self.effort = effort
        self.hrZones = hrZones
        self.pain = pain
        self.notes = notes
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, date, kind, status, calories, pain, notes
        case blockID = "block_id"
        case dayIndex = "day_index"
        case durationMin = "duration_min"
        case totalCalories = "total_calories"
        case avgHR = "avg_hr"
        case peakHR = "peak_hr"
        case effort = "effort_1_10"
        case hrZones = "hr_zones"
        case createdAt = "created_at"
    }

    /// A training session still being logged.
    public var isOpen: Bool {
        kind == "training" && (status == "planned" || status == "partial")
    }

    static let selectColumns = "id,date,block_id,day_index,kind,status,duration_min,calories,total_calories,avg_hr,peak_hr,hr_zones,effort_1_10,pain,notes,created_at"
}

public struct SessionExerciseRecord: Codable, Hashable, Sendable, Identifiable {
    /// The `deviation_note` the web app writes when an exercise is skipped.
    public static let skippedNote = "skipped"

    public var id: String
    public var sessionID: String
    public var slotID: String?
    public var exerciseID: String
    public var position: Int
    public var targetWeight: Double?
    public var targetUnit: WeightUnit?
    public var targetReps: Int?
    public var targetSets: Int?
    public var deviationNote: String?

    public init(
        id: String,
        sessionID: String,
        slotID: String?,
        exerciseID: String,
        position: Int,
        targetWeight: Double?,
        targetUnit: WeightUnit?,
        targetReps: Int?,
        targetSets: Int?,
        deviationNote: String? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.slotID = slotID
        self.exerciseID = exerciseID
        self.position = position
        self.targetWeight = targetWeight
        self.targetUnit = targetUnit
        self.targetReps = targetReps
        self.targetSets = targetSets
        self.deviationNote = deviationNote
    }

    public init(_ insert: SessionExerciseInsert) {
        self.init(
            id: insert.id,
            sessionID: insert.sessionID,
            slotID: insert.slotID,
            exerciseID: insert.exerciseID,
            position: insert.position,
            targetWeight: insert.targetWeight,
            targetUnit: insert.targetUnit,
            targetReps: insert.targetReps,
            targetSets: insert.targetSets
        )
    }

    enum CodingKeys: String, CodingKey {
        case id, position
        case sessionID = "session_id"
        case slotID = "slot_id"
        case exerciseID = "exercise_id"
        case targetWeight = "target_weight"
        case targetUnit = "target_unit"
        case targetReps = "target_reps"
        case targetSets = "target_sets"
        case deviationNote = "deviation_note"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        slotID = try c.decodeIfPresent(String.self, forKey: .slotID)
        exerciseID = try c.decode(String.self, forKey: .exerciseID)
        position = try c.decode(Int.self, forKey: .position)
        targetWeight = try c.decodeNumericIfPresent(forKey: .targetWeight)
        targetUnit = try c.decodeIfPresent(WeightUnit.self, forKey: .targetUnit)
        targetReps = try c.decodeIfPresent(Int.self, forKey: .targetReps)
        targetSets = try c.decodeIfPresent(Int.self, forKey: .targetSets)
        deviationNote = try c.decodeIfPresent(String.self, forKey: .deviationNote)
    }

    public var isSkipped: Bool {
        deviationNote == Self.skippedNote
    }

    static let selectColumns = "id,session_id,slot_id,exercise_id,position,target_weight,target_unit,target_reps,target_sets,deviation_note"
}

public struct SetRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var sessionExerciseID: String
    public var setNo: Int
    public var weight: Double?
    public var unit: WeightUnit?
    public var reps: Int?
    public var partial: Bool
    public var done: Bool

    public init(
        id: String,
        sessionExerciseID: String,
        setNo: Int,
        weight: Double?,
        unit: WeightUnit?,
        reps: Int?,
        partial: Bool = false,
        done: Bool = true
    ) {
        self.id = id
        self.sessionExerciseID = sessionExerciseID
        self.setNo = setNo
        self.weight = weight
        self.unit = unit
        self.reps = reps
        self.partial = partial
        self.done = done
    }

    public init(_ insert: SetInsert) {
        self.init(
            id: insert.id,
            sessionExerciseID: insert.sessionExerciseID,
            setNo: insert.setNo,
            weight: insert.weight,
            unit: insert.unit,
            reps: insert.reps,
            partial: insert.partial,
            done: insert.done
        )
    }

    enum CodingKeys: String, CodingKey {
        case id, weight, unit, reps, partial, done
        case sessionExerciseID = "session_exercise_id"
        case setNo = "set_no"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sessionExerciseID = try c.decode(String.self, forKey: .sessionExerciseID)
        setNo = try c.decode(Int.self, forKey: .setNo)
        weight = try c.decodeNumericIfPresent(forKey: .weight)
        unit = try c.decodeIfPresent(WeightUnit.self, forKey: .unit)
        reps = try c.decodeIfPresent(Int.self, forKey: .reps)
        partial = try c.decodeIfPresent(Bool.self, forKey: .partial) ?? false
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
    }

    static let selectColumns = "id,session_exercise_id,set_no,weight,unit,reps,partial,done"
}

public struct BlockRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var startsOn: LocalDate?
    public var createdAt: String?

    public init(id: String, name: String, startsOn: LocalDate? = nil, createdAt: String? = nil) {
        self.id = id
        self.name = name
        self.startsOn = startsOn
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name
        case startsOn = "starts_on"
        case createdAt = "created_at"
    }
}

/// A `rotation_next` row: which day of the active block comes next.
public struct RotationRecord: Codable, Hashable, Sendable {
    public var blockID: String?
    public var dayIndex: Int?
    public var dayID: String?
    public var dayName: String?

    public init(blockID: String?, dayIndex: Int?, dayID: String?, dayName: String?) {
        self.blockID = blockID
        self.dayIndex = dayIndex
        self.dayID = dayID
        self.dayName = dayName
    }

    enum CodingKeys: String, CodingKey {
        case blockID = "block_id"
        case dayIndex = "day_index"
        case dayID = "day_id"
        case dayName = "day_name"
    }
}

/// An `ai_jobs` row, with the columns Today's reminders read.
public struct JobRecord: Codable, Hashable, Sendable {
    public var kind: String
    public var status: String
    public var instructions: String?
    public var createdAt: String?
    public var finishedAt: String?

    public init(kind: String, status: String, instructions: String? = nil, createdAt: String? = nil, finishedAt: String? = nil) {
        self.kind = kind
        self.status = status
        self.instructions = instructions
        self.createdAt = createdAt
        self.finishedAt = finishedAt
    }

    enum CodingKeys: String, CodingKey {
        case kind, status, instructions
        case createdAt = "created_at"
        case finishedAt = "finished_at"
    }
}

/// A `weekly_muscle_volume` row. Encodes with the view's column names, which is
/// what `volumeVsTarget` in engine.js reads.
public struct WeeklyVolumeRow: Codable, Hashable, Sendable {
    public var weekStart: LocalDate
    public var muscle: String
    public var totalSets: Double
    public var directSets: Double?
    public var indirectSets: Double?

    public init(
        weekStart: LocalDate,
        muscle: String,
        totalSets: Double,
        directSets: Double? = nil,
        indirectSets: Double? = nil
    ) {
        self.weekStart = weekStart
        self.muscle = muscle
        self.totalSets = totalSets
        self.directSets = directSets
        self.indirectSets = indirectSets
    }

    enum CodingKeys: String, CodingKey {
        case muscle
        case weekStart = "week_start"
        case totalSets = "total_sets"
        case directSets = "direct_sets"
        case indirectSets = "indirect_sets"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weekStart = try c.decode(LocalDate.self, forKey: .weekStart)
        muscle = try c.decode(String.self, forKey: .muscle)
        totalSets = try c.decodeNumericIfPresent(forKey: .totalSets) ?? 0
        directSets = try c.decodeNumericIfPresent(forKey: .directSets)
        indirectSets = try c.decodeNumericIfPresent(forKey: .indirectSets)
    }
}

/// One logged set from the `lift_history` view, used to build per-lift trends.
public struct LiftHistoryRow: Codable, Hashable, Sendable {
    public var sessionID: String
    public var date: LocalDate
    public var exerciseID: String
    public var setNo: Int
    public var weight: Double?
    public var unit: WeightUnit?
    public var reps: Int?
    public var partial: Bool

    public init(
        sessionID: String,
        date: LocalDate,
        exerciseID: String,
        setNo: Int,
        weight: Double?,
        unit: WeightUnit?,
        reps: Int?,
        partial: Bool = false
    ) {
        self.sessionID = sessionID
        self.date = date
        self.exerciseID = exerciseID
        self.setNo = setNo
        self.weight = weight
        self.unit = unit
        self.reps = reps
        self.partial = partial
    }

    enum CodingKeys: String, CodingKey {
        case date, weight, unit, reps, partial
        case sessionID = "session_id"
        case exerciseID = "exercise_id"
        case setNo = "set_no"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        date = try c.decode(LocalDate.self, forKey: .date)
        exerciseID = try c.decode(String.self, forKey: .exerciseID)
        setNo = try c.decode(Int.self, forKey: .setNo)
        weight = try c.decodeNumericIfPresent(forKey: .weight)
        unit = try c.decodeIfPresent(WeightUnit.self, forKey: .unit)
        reps = try c.decodeIfPresent(Int.self, forKey: .reps)
        partial = try c.decodeIfPresent(Bool.self, forKey: .partial) ?? false
    }
}

/// A `body_trend` view row: weekly average body weight and 3-week rate.
/// Encodes with the view's column names, which `bodyStatus` in engine.js reads.
public struct BodyTrendRow: Codable, Hashable, Sendable {
    public var weekStart: LocalDate
    public var avgWeight: Double?
    public var unit: WeightUnit?
    public var entries: Int?
    public var rate3w: Double?

    public init(
        weekStart: LocalDate,
        avgWeight: Double?,
        unit: WeightUnit? = .kg,
        entries: Int? = nil,
        rate3w: Double? = nil
    ) {
        self.weekStart = weekStart
        self.avgWeight = avgWeight
        self.unit = unit
        self.entries = entries
        self.rate3w = rate3w
    }

    enum CodingKeys: String, CodingKey {
        case unit, entries
        case weekStart = "week_start"
        case avgWeight = "avg_weight"
        case rate3w = "rate_3w"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weekStart = try c.decode(LocalDate.self, forKey: .weekStart)
        avgWeight = try c.decodeNumericIfPresent(forKey: .avgWeight)
        unit = try c.decodeIfPresent(WeightUnit.self, forKey: .unit)
        entries = try c.decodeIfPresent(Int.self, forKey: .entries)
        rate3w = try c.decodeNumericIfPresent(forKey: .rate3w)
    }
}

/// A `training_rate` view row: observed sessions per week over the last 4 weeks.
public struct TrainingRateRow: Codable, Hashable, Sendable {
    public var perWeek4w: Double?

    public init(perWeek4w: Double? = nil) {
        self.perWeek4w = perWeek4w
    }

    enum CodingKeys: String, CodingKey {
        case perWeek4w = "per_week_4w"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        perWeek4w = try c.decodeNumericIfPresent(forKey: .perWeek4w)
    }
}

// Write shapes. Each mirrors the object `app/js` passes to `store.write`, key
// for key. Nulls are written out, because PostgREST requires every row of a
// bulk insert to have the same keys. `user_id` is defaulted by the database.

/// `startSession` in screens-today.js.
public struct SessionInsert: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let date: LocalDate
    public let blockID: String?
    public let dayIndex: Int?
    public let kind: String
    public let status: String

    public init(id: String, date: LocalDate, blockID: String?, dayIndex: Int?) {
        self.id = id
        self.date = date
        self.blockID = blockID
        self.dayIndex = dayIndex
        kind = "training"
        status = "planned"
    }

    enum CodingKeys: String, CodingKey {
        case id, date, kind, status
        case blockID = "block_id"
        case dayIndex = "day_index"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(date, forKey: .date)
        try c.encodeOrNull(blockID, forKey: .blockID)
        try c.encodeOrNull(dayIndex, forKey: .dayIndex)
        try c.encode(kind, forKey: .kind)
        try c.encode(status, forKey: .status)
    }
}

/// One frozen target per slot, written with the session in `startSession`.
public struct SessionExerciseInsert: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let sessionID: String
    public let slotID: String?
    public let exerciseID: String
    public let position: Int
    public let targetWeight: Double?
    public let targetUnit: WeightUnit?
    public let targetReps: Int?
    public let targetSets: Int?

    /// The unit is dropped with no weight, as the table's check requires.
    public init(
        id: String,
        sessionID: String,
        slotID: String?,
        exerciseID: String,
        position: Int,
        targetWeight: Double?,
        targetUnit: WeightUnit?,
        targetReps: Int?,
        targetSets: Int?
    ) {
        self.id = id
        self.sessionID = sessionID
        self.slotID = slotID
        self.exerciseID = exerciseID
        self.position = position
        self.targetWeight = targetWeight
        self.targetUnit = targetWeight == nil ? nil : targetUnit
        self.targetReps = targetReps
        self.targetSets = targetSets
    }

    enum CodingKeys: String, CodingKey {
        case id, position
        case sessionID = "session_id"
        case slotID = "slot_id"
        case exerciseID = "exercise_id"
        case targetWeight = "target_weight"
        case targetUnit = "target_unit"
        case targetReps = "target_reps"
        case targetSets = "target_sets"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(sessionID, forKey: .sessionID)
        try c.encodeOrNull(slotID, forKey: .slotID)
        try c.encode(exerciseID, forKey: .exerciseID)
        try c.encode(position, forKey: .position)
        try c.encodeOrNull(targetWeight, forKey: .targetWeight)
        try c.encodeOrNull(targetUnit, forKey: .targetUnit)
        try c.encodeOrNull(targetReps, forKey: .targetReps)
        try c.encodeOrNull(targetSets, forKey: .targetSets)
    }
}

/// A logged set, as `prescribedRows` in screens-workout.js builds it.
public struct SetInsert: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let sessionExerciseID: String
    public let setNo: Int
    public let weight: Double?
    public let unit: WeightUnit?
    public let reps: Int?
    public let partial: Bool
    public let done: Bool

    public init(id: String, sessionExerciseID: String, setNo: Int, weight: Double?, unit: WeightUnit?, reps: Int?, partial: Bool = false) {
        self.id = id
        self.sessionExerciseID = sessionExerciseID
        self.setNo = setNo
        self.weight = weight
        self.unit = weight == nil ? nil : unit
        self.reps = reps
        self.partial = partial
        done = true
    }

    enum CodingKeys: String, CodingKey {
        case id, weight, unit, reps, partial, done
        case sessionExerciseID = "session_exercise_id"
        case setNo = "set_no"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(sessionExerciseID, forKey: .sessionExerciseID)
        try c.encode(setNo, forKey: .setNo)
        try c.encodeOrNull(weight, forKey: .weight)
        try c.encodeOrNull(unit, forKey: .unit)
        try c.encodeOrNull(reps, forKey: .reps)
        try c.encode(partial, forKey: .partial)
        try c.encode(done, forKey: .done)
    }
}

/// A correction to a logged set, as `save-sets` in screens-workout.js writes it.
public struct SetUpdate: Codable, Hashable, Sendable {
    public let weight: Double?
    public let unit: WeightUnit?
    public let reps: Int?
    public let partial: Bool
    public let done: Bool

    public init(weight: Double?, unit: WeightUnit?, reps: Int?, partial: Bool = false) {
        self.weight = weight
        self.unit = weight == nil ? nil : unit
        self.reps = reps
        self.partial = partial
        done = true
    }

    public init(restoring set: SetRecord) {
        weight = set.weight
        unit = set.unit
        reps = set.reps
        partial = set.partial
        done = set.done
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeOrNull(weight, forKey: .weight)
        try c.encodeOrNull(unit, forKey: .unit)
        try c.encodeOrNull(reps, forKey: .reps)
        try c.encode(partial, forKey: .partial)
        try c.encode(done, forKey: .done)
    }
}

/// Updates `deviation_note` on a `session_exercises` row (e.g. `"skipped"`, or
/// nil to undo skip), matching `skip-exercise` / `unskip-exercise` on the web.
public struct SessionExerciseDeviation: Codable, Hashable, Sendable {
    public let deviationNote: String?

    public init(deviationNote: String?) {
        self.deviationNote = deviationNote
    }

    enum CodingKeys: String, CodingKey {
        case deviationNote = "deviation_note"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeOrNull(deviationNote, forKey: .deviationNote)
    }
}

/// The Finish sheet, as `save-finish` in screens-workout.js writes it.
public struct SessionFinish: Codable, Hashable, Sendable {
    public let status: String
    public let durationMin: Int?
    public let calories: Int?
    public let totalCalories: Int?
    public let avgHR: Int?
    public let peakHR: Int?
    public let effort: Int?
    public let hrZones: JSONValue?
    public let pain: String
    public let notes: String?

    public init(
        status: String,
        durationMin: Int?,
        calories: Int?,
        totalCalories: Int?,
        avgHR: Int?,
        peakHR: Int?,
        effort: Int?,
        hrZones: JSONValue?,
        pain: String,
        notes: String?
    ) {
        self.status = status
        self.durationMin = durationMin
        self.calories = calories
        self.totalCalories = totalCalories
        self.avgHR = avgHR
        self.peakHR = peakHR
        self.effort = effort
        self.hrZones = hrZones
        self.pain = pain
        self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case status, calories, pain, notes
        case durationMin = "duration_min"
        case totalCalories = "total_calories"
        case avgHR = "avg_hr"
        case peakHR = "peak_hr"
        case effort = "effort_1_10"
        case hrZones = "hr_zones"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)
        try c.encodeOrNull(durationMin, forKey: .durationMin)
        try c.encodeOrNull(calories, forKey: .calories)
        try c.encodeOrNull(totalCalories, forKey: .totalCalories)
        try c.encodeOrNull(avgHR, forKey: .avgHR)
        try c.encodeOrNull(peakHR, forKey: .peakHR)
        try c.encodeOrNull(effort, forKey: .effort)
        try c.encodeOrNull(hrZones, forKey: .hrZones)
        try c.encode(pain, forKey: .pain)
        try c.encodeOrNull(notes, forKey: .notes)
    }

    /// Port of `hrZonesPayload` in screens-workout.js: screenshots attached on an
    /// earlier save are kept, so saving again never detaches them.
    public static func hrZones(text: String, existing: JSONValue?) -> JSONValue? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var shots: [JSONValue] = []
        if case .array(let earlier)? = existing?["shots"] {
            for shot in earlier where !shots.contains(shot) { shots.append(shot) }
        }
        if raw.isEmpty && shots.isEmpty { return nil }
        var object: [String: JSONValue] = [:]
        if !raw.isEmpty { object["raw"] = .string(raw) }
        if !shots.isEmpty { object["shots"] = .array(shots) }
        return .object(object)
    }
}

/// Reads a `timestamptz` as PostgREST returns it, whose fraction can run to
/// microseconds, which `ISO8601DateFormatter` does not reliably accept.
public enum Timestamp {
    public static func parse(_ text: String?) -> Date? {
        guard var text, !text.isEmpty else { return nil }
        if let dot = text.firstIndex(of: ".") {
            let end = text[text.index(after: dot)...].firstIndex { !$0.isNumber } ?? text.endIndex
            text.removeSubrange(dot..<end)
        }
        return ISO8601DateFormatter().date(from: text)
    }
}

extension KeyedEncodingContainer {
    mutating func encodeOrNull<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) } else { try encodeNil(forKey: key) }
    }
}

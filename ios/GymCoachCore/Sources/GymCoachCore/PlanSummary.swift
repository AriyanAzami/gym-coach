import Foundation

/// The next session of the active block, small enough to send to the watch.
public struct PlanSummary: Hashable, Sendable, Codable {
    public var date: LocalDate
    public var dayIndex: Int?
    public var dayName: String
    public var warmupNote: String?
    public var slots: [PlanSlot]
    /// Session-level warnings from real data (deload banner, recent pain note, rest window).
    public var sessionWarnings: [String]
    public var blockID: String?
    public var sessionID: String?

    public init(
        date: LocalDate,
        dayIndex: Int?,
        dayName: String,
        warmupNote: String?,
        slots: [PlanSlot],
        sessionWarnings: [String] = [],
        blockID: String? = nil,
        sessionID: String? = nil
    ) {
        self.date = date
        self.dayIndex = dayIndex
        self.dayName = dayName
        self.warmupNote = warmupNote
        self.slots = slots
        self.sessionWarnings = sessionWarnings
        self.blockID = blockID
        self.sessionID = sessionID
    }

    enum CodingKeys: String, CodingKey {
        case date, dayIndex, dayName, warmupNote, slots, sessionWarnings, blockID, sessionID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(LocalDate.self, forKey: .date)
        dayIndex = try c.decodeIfPresent(Int.self, forKey: .dayIndex)
        dayName = try c.decode(String.self, forKey: .dayName)
        warmupNote = try c.decodeIfPresent(String.self, forKey: .warmupNote)
        slots = try c.decode([PlanSlot].self, forKey: .slots)
        sessionWarnings = try c.decodeIfPresent([String].self, forKey: .sessionWarnings) ?? []
        blockID = try c.decodeIfPresent(String.self, forKey: .blockID)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
    }

    /// True only when this plan is for the given local calendar date.
    public func isForDate(_ localDate: LocalDate) -> Bool {
        date == localDate
    }

    /// True only when this plan matches today's local date in `timeZone`.
    public func isForToday(now: Date = Date(), timeZone: TimeZone = .autoupdatingCurrent) -> Bool {
        isForDate(LocalDate(now, timeZone: timeZone))
    }
}

public struct PlanSlot: Hashable, Sendable, Codable, Identifiable {
    public var position: Int
    public var exerciseName: String
    public var sets: Int
    public var repMin: Int
    public var repMax: Int
    public var restSeconds: Int?
    public var notes: String?
    /// No view stores a target load (`block_slots` has no weight column; the
    /// web app works targets out in `engine.js`), so the REST client leaves
    /// these nil. The phone fills them from `CoachEngine`.
    public var targetLoad: Double?
    public var targetUnit: WeightUnit?
    /// One load step in `targetUnit`, from the engine's `incrementFor`. Nil when
    /// the phone could not work one out, or the plan came from a 1.0.0 phone.
    public var loadStep: Double?
    public var slotID: String?
    public var exerciseID: String?
    public var targetReps: Int?
    public var perHand: Bool
    /// Form cues and slot notes ("do"), sourced only from `exercises.cues` and `block_slots.notes`.
    public var doCues: [String]
    /// Warnings and flags ("don't"), sourced only from `exercises.flag` and stall/backoff labels.
    public var dontCues: [String]

    public var id: String {
        slotID ?? "\(position)-\(exerciseName)"
    }

    public var resolvedTargetReps: Int {
        targetReps ?? repMin
    }

    public init(
        position: Int,
        exerciseName: String,
        sets: Int,
        repMin: Int,
        repMax: Int,
        restSeconds: Int? = nil,
        notes: String? = nil,
        targetLoad: Double? = nil,
        targetUnit: WeightUnit? = nil,
        slotID: String? = nil,
        exerciseID: String? = nil,
        targetReps: Int? = nil,
        perHand: Bool = false,
        doCues: [String] = [],
        dontCues: [String] = [],
        loadStep: Double? = nil
    ) {
        self.position = position
        self.exerciseName = exerciseName
        self.sets = sets
        self.repMin = repMin
        self.repMax = repMax
        self.restSeconds = restSeconds
        self.notes = notes
        self.targetLoad = targetLoad
        self.targetUnit = targetUnit
        self.slotID = slotID
        self.exerciseID = exerciseID
        self.targetReps = targetReps
        self.perHand = perHand
        self.doCues = doCues
        self.dontCues = dontCues
        self.loadStep = loadStep
    }

    enum CodingKeys: String, CodingKey {
        case position, exerciseName, sets, repMin, repMax, restSeconds, notes
        case targetLoad, targetUnit, slotID, exerciseID, targetReps, perHand
        case doCues, dontCues, loadStep
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        position = try c.decode(Int.self, forKey: .position)
        exerciseName = try c.decode(String.self, forKey: .exerciseName)
        sets = try c.decode(Int.self, forKey: .sets)
        repMin = try c.decode(Int.self, forKey: .repMin)
        repMax = try c.decode(Int.self, forKey: .repMax)
        restSeconds = try c.decodeIfPresent(Int.self, forKey: .restSeconds)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        targetLoad = try c.decodeIfPresent(Double.self, forKey: .targetLoad)
        targetUnit = try c.decodeIfPresent(WeightUnit.self, forKey: .targetUnit)
        slotID = try c.decodeIfPresent(String.self, forKey: .slotID)
        exerciseID = try c.decodeIfPresent(String.self, forKey: .exerciseID)
        targetReps = try c.decodeIfPresent(Int.self, forKey: .targetReps)
        perHand = try c.decodeIfPresent(Bool.self, forKey: .perHand) ?? false
        doCues = try c.decodeIfPresent([String].self, forKey: .doCues) ?? []
        dontCues = try c.decodeIfPresent([String].self, forKey: .dontCues) ?? []
        loadStep = try c.decodeIfPresent(Double.self, forKey: .loadStep)
    }
}

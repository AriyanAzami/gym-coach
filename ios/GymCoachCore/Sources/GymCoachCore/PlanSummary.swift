import Foundation

/// The next session of the active block, small enough to send to the watch.
public struct PlanSummary: Hashable, Sendable, Codable {
    public var date: LocalDate
    public var dayIndex: Int?
    public var dayName: String
    public var warmupNote: String?
    public var slots: [PlanSlot]

    public init(date: LocalDate, dayIndex: Int?, dayName: String, warmupNote: String?, slots: [PlanSlot]) {
        self.date = date
        self.dayIndex = dayIndex
        self.dayName = dayName
        self.warmupNote = warmupNote
        self.slots = slots
    }
}

public struct PlanSlot: Hashable, Sendable, Codable {
    public var position: Int
    public var exerciseName: String
    public var sets: Int
    public var repMin: Int
    public var repMax: Int
    public var restSeconds: Int?
    public var notes: String?
    /// No view stores a target load (`block_slots` has no weight column; the
    /// web app works targets out in `engine.js`), so the REST client leaves
    /// these nil. The phone may fill them from another source.
    public var targetLoad: Double?
    public var targetUnit: WeightUnit?

    public init(
        position: Int,
        exerciseName: String,
        sets: Int,
        repMin: Int,
        repMax: Int,
        restSeconds: Int? = nil,
        notes: String? = nil,
        targetLoad: Double? = nil,
        targetUnit: WeightUnit? = nil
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
    }
}

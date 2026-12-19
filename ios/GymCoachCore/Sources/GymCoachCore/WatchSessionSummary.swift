import Foundation

/// One set completed during a guided Apple Watch session. Its `id` is generated
/// on the Watch so resending the summary never inserts a second row in `sets`.
public struct WatchCompletedSet: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    public var slotPosition: Int
    public var slotID: String?
    public var exerciseID: String?
    public var exerciseName: String
    public var setNumber: Int
    public var weight: Double?
    public var unit: WeightUnit?
    public var reps: Int
    public var partial: Bool
    public var completedAt: Date

    public init(
        id: String,
        slotPosition: Int,
        slotID: String? = nil,
        exerciseID: String? = nil,
        exerciseName: String,
        setNumber: Int,
        weight: Double?,
        unit: WeightUnit?,
        reps: Int,
        partial: Bool = false,
        completedAt: Date
    ) {
        self.id = id
        self.slotPosition = slotPosition
        self.slotID = slotID
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.setNumber = setNumber
        self.weight = weight
        self.unit = weight == nil ? nil : unit
        self.reps = reps
        self.partial = partial
        self.completedAt = completedAt
    }
}

/// Completed Watch workout payload sent to the iPhone over WatchConnectivity.
public struct WatchSessionSummary: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    public var date: LocalDate
    public var dayIndex: Int?
    public var dayName: String
    public var startedAt: Date
    public var endedAt: Date
    public var completedSets: [WatchCompletedSet]
    public var workout: WorkoutSummary
    public var sessionID: String?

    public init(
        id: String,
        date: LocalDate,
        dayIndex: Int? = nil,
        dayName: String,
        startedAt: Date,
        endedAt: Date,
        completedSets: [WatchCompletedSet],
        workout: WorkoutSummary,
        sessionID: String? = nil
    ) {
        self.id = id
        self.date = date
        self.dayIndex = dayIndex
        self.dayName = dayName
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.completedSets = completedSets
        self.workout = workout
        self.sessionID = sessionID
    }

    enum CodingKeys: String, CodingKey {
        case id, date, dayIndex, dayName, startedAt, endedAt, completedSets, workout, sessionID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        date = try c.decode(LocalDate.self, forKey: .date)
        dayIndex = try c.decodeIfPresent(Int.self, forKey: .dayIndex)
        dayName = try c.decode(String.self, forKey: .dayName)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = try c.decode(Date.self, forKey: .endedAt)
        completedSets = try c.decode([WatchCompletedSet].self, forKey: .completedSets)
        workout = try c.decode(WorkoutSummary.self, forKey: .workout)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
    }
}

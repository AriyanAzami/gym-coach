import Foundation
import GymCoachCore
@testable import GymCoach

/// Stands in for PostgREST. Rows are keyed by their id, so a resent insert is a
/// no-op as it is behind the real primary key.
actor FakeServer {
    private(set) var received: [PendingWrite] = []
    private var stored: [String: String] = [:]
    private var lostReplies = 0

    /// The next write lands, but its reply never reaches the phone.
    func loseNextReply() {
        lostReplies += 1
    }

    func receive(_ write: PendingWrite) throws {
        received.append(write)
        switch write.action {
        case .insert:
            for id in write.rowIDs where stored[id] == nil { stored[id] = write.table }
        case .delete:
            for id in write.rowIDs { stored[id] = nil }
        case .update:
            break
        }
        if lostReplies > 0 {
            lostReplies -= 1
            throw WriteFailure.retryable("The network connection was lost.")
        }
    }

    func rowCount(in table: String) -> Int {
        stored.values.filter { $0 == table }.count
    }

    func writes(to table: String) -> [PendingWrite] {
        received.filter { $0.table == table }
    }
}

@MainActor
final class FakeTrainingBackend: TrainingBackend {
    var data: TrainingData
    var loadError: (any Error)?
    var online = true
    let server = FakeServer()

    init(data: TrainingData = TrainingFixture.data()) {
        self.data = data
    }

    func load(today: LocalDate) async throws -> TrainingData {
        if let loadError { throw loadError }
        return data
    }

    func loadSession(_ session: SessionRecord) async throws -> SessionDetail {
        guard online else { throw SupabaseError.transport("The Internet connection appears to be offline.") }
        return SessionDetail(session: session)
    }

    func writer() async throws -> @Sendable (PendingWrite) async throws -> Void {
        guard online else { throw SupabaseError.transport("The Internet connection appears to be offline.") }
        let server = self.server
        return { try await server.receive($0) }
    }
}

@MainActor
final class FakeRestAlerts: RestAlerts {
    private(set) var scheduled: [Date] = []
    private(set) var cancelled = 0

    func restStarted(endsAt: Date, title: String, body: String) {
        scheduled.append(endsAt)
    }

    func restCancelled() {
        cancelled += 1
    }
}

/// A store with no file, a fixed clock, numbered ids and no background flush,
/// so a test decides when writes leave the queue.
@MainActor
func makeTrainingStore(_ backend: FakeTrainingBackend, clock: Box<Date> = Box(TrainingFixture.now)) -> TrainingStore {
    let counter = Box(0)
    return TrainingStore(
        backend: backend,
        outbox: Outbox(fileURL: nil),
        now: { clock.value },
        timeZone: TestData.utc,
        newID: {
            counter.value += 1
            return String(format: "00000000-0000-4000-8000-%012ld", counter.value)
        },
        flushesInBackground: false
    )
}

/// One fabricated block: Upper A is a barbell compound and a cable isolation,
/// Lower A is a single squat.
enum TrainingFixture {
    typealias E = CoachEngine

    static let today = TestData.day("2026-03-02")
    static let now = TestData.at("2026-03-02T17:30:00Z")

    static let rules = json("""
    {
      "units": { "weight": "kg", "body": "kg" },
      "progression": {
        "scheme": "double",
        "increments": { "barbell": 2.5, "dumbbell": 2, "machine": 5, "cable": 2.5 },
        "increment_unit": "kg",
        "most_recent_entry_decides": true,
        "partials_count": false
      },
      "stall": { "sessions_to_trigger": 3, "interventions": ["move_earlier", "lengthen_rest", "add_set", "change_variation"] },
      "session": { "rest_s": { "compound": 150, "isolation": 75 } },
      "opener": { "policy": "conservative", "label": "first exposure", "fraction_of_similar": 0.7 },
      "rotation": { "complete_fraction": 0.6 },
      "volume": { "min_weekly_sets": { "default": 10 } },
      "priority": ["chest", "back"]
    }
    """)

    static let bench = E.Exercise(id: "ex-bench", name: "Bench press", equipment: "barbell", primaryMuscle: "chest",
                                  secondaryMuscles: ["triceps"])
    static let row = E.Exercise(id: "ex-row", name: "Cable row", equipment: "cable", primaryMuscle: "back")
    static let squat = E.Exercise(id: "ex-squat", name: "Back squat", equipment: "barbell", primaryMuscle: "quads",
                                  secondaryMuscles: ["glutes"])

    static let upper = E.Day(id: "day-a", dayIndex: 0, name: "Upper A")
    static let lower = E.Day(id: "day-b", dayIndex: 1, name: "Lower A")

    static let benchSlot = E.Slot(id: "slot-bench", dayId: "day-a", position: 0, exerciseId: "ex-bench", sets: 3, repMin: 6, repMax: 8)
    static let rowSlot = E.Slot(id: "slot-row", dayId: "day-a", position: 1, exerciseId: "ex-row", sets: 2, repMin: 10, repMax: 12, restS: 90)
    static let squatSlot = E.Slot(id: "slot-squat", dayId: "day-b", position: 0, exerciseId: "ex-squat", sets: 3, repMin: 5, repMax: 8)

    static let benchState = E.LiftState(
        exerciseId: "ex-bench", primaryMuscle: "chest", equipment: "barbell", loadMode: .total,
        lastWeight: 60, lastUnit: .kg, lastReps: [8, 8, 8], lastFullReps: [8, 8, 8], lastSets: 3,
        lastDate: TestData.day("2026-02-26"), stallCount: 0, floorMissCount: 0
    )

    static let block = BlockRecord(id: "block-1", name: "Strength block", startsOn: TestData.day("2026-02-23"))

    static func data() -> TrainingData {
        var data = TrainingData()
        data.rules = rules
        data.exercises = [bench, row, squat]
        data.activeBlock = block
        data.days = [upper, lower]
        data.slots = [benchSlot, rowSlot, squatSlot]
        data.liftState = [benchState]
        data.rotation = RotationRecord(blockID: "block-1", dayIndex: 0, dayID: "day-a", dayName: "Upper A")
        data.weeklyVolume = [
            WeeklyVolumeRow(weekStart: today, muscle: "chest", totalSets: 4),
            WeeklyVolumeRow(weekStart: today, muscle: "back", totalSets: 12),
        ]
        return data
    }

    static func json(_ text: String) -> JSONValue {
        try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }
}

import Foundation
import GymCoachCore

/// What Today and Log read, as `store.state` holds it in the web app. Rows that
/// engine.js reads are kept in the engine's own types, so they cross into the
/// engine unchanged.
struct TrainingData: Codable, Sendable {
    var userID: String?
    var rules: JSONValue?
    var exercises: [CoachEngine.Exercise] = []
    var activeBlock: BlockRecord?
    var days: [CoachEngine.Day] = []
    var slots: [CoachEngine.Slot] = []
    var liftState: [CoachEngine.LiftState] = []
    var rotation: RotationRecord?
    var sessions: [SessionRecord] = []
    var jobs: [JobRecord] = []
    var availability: [AvailabilityRow] = []
    var weeklyVolume: [WeeklyVolumeRow] = []
    var bodyMetrics: [BodyMetricRow] = []
    var bodyTrend: [BodyTrendRow] = []
    var trainingRate: TrainingRateRow?

    enum CodingKeys: String, CodingKey {
        case userID, rules, exercises, activeBlock, days, slots, liftState
        case rotation, sessions, jobs, availability, weeklyVolume
        case bodyMetrics, bodyTrend, trainingRate
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userID = try c.decodeIfPresent(String.self, forKey: .userID)
        rules = try c.decodeIfPresent(JSONValue.self, forKey: .rules)
        exercises = try c.decodeIfPresent([CoachEngine.Exercise].self, forKey: .exercises) ?? []
        activeBlock = try c.decodeIfPresent(BlockRecord.self, forKey: .activeBlock)
        days = try c.decodeIfPresent([CoachEngine.Day].self, forKey: .days) ?? []
        slots = try c.decodeIfPresent([CoachEngine.Slot].self, forKey: .slots) ?? []
        liftState = try c.decodeIfPresent([CoachEngine.LiftState].self, forKey: .liftState) ?? []
        rotation = try c.decodeIfPresent(RotationRecord.self, forKey: .rotation)
        sessions = try c.decodeIfPresent([SessionRecord].self, forKey: .sessions) ?? []
        jobs = try c.decodeIfPresent([JobRecord].self, forKey: .jobs) ?? []
        availability = try c.decodeIfPresent([AvailabilityRow].self, forKey: .availability) ?? []
        weeklyVolume = try c.decodeIfPresent([WeeklyVolumeRow].self, forKey: .weeklyVolume) ?? []
        bodyMetrics = try c.decodeIfPresent([BodyMetricRow].self, forKey: .bodyMetrics) ?? []
        bodyTrend = try c.decodeIfPresent([BodyTrendRow].self, forKey: .bodyTrend) ?? []
        trainingRate = try c.decodeIfPresent(TrainingRateRow.self, forKey: .trainingRate)
    }

    func exercise(_ id: String) -> CoachEngine.Exercise? {
        exercises.first { $0.id == id }
    }

    func slot(_ id: String?) -> CoachEngine.Slot? {
        guard let id else { return nil }
        return slots.first { $0.id == id }
    }

    mutating func apply(_ write: PendingWrite) {
        SessionRecord.apply(write, to: &sessions)
    }
}

struct TrainingWriter: Sendable {
    let userID: String?
    let send: @Sendable (PendingWrite) async throws -> Void
}

@MainActor
protocol TrainingBackend: AnyObject {
    func load(today: LocalDate) async throws -> TrainingData
    func loadSession(_ session: SessionRecord) async throws -> SessionDetail
    func loadLiftHistory(exerciseID: String) async throws -> [LiftHistoryRow]
    /// A sender for the outbox, signed in for one flush, along with the token's user id.
    func writer() async throws -> TrainingWriter
}

extension TrainingBackend {
    func loadLiftHistory(exerciseID: String) async throws -> [LiftHistoryRow] { [] }
}

/// Reads and writes over PostgREST with the session borrowed from the web view.
@MainActor
final class SupabaseTrainingBackend: TrainingBackend {
    private let tokenProvider: @MainActor () async throws -> SessionToken
    private let makeREST: @MainActor (String) -> SupabaseREST

    init(tokenProvider: @escaping @MainActor () async throws -> SessionToken, makeREST: @escaping @MainActor (String) -> SupabaseREST) {
        self.tokenProvider = tokenProvider
        self.makeREST = makeREST
    }

    /// The same reads as `loadFromServer` in store.js. The optional ones fall
    /// back to nothing on an error there, and do here.
    func load(today: LocalDate) async throws -> TrainingData {
        let token = try await tokenProvider()
        let rest = makeREST(token.accessToken)
        async let rules = rest.latestRules()
        async let exercises: [CoachEngine.Exercise] = rest.rows(.exercises)
        async let blocks: [BlockRecord] = rest.rows(.activeBlock)
        async let liftState: [CoachEngine.LiftState] = rest.rows(.liftState)
        async let rotation: [RotationRecord] = rest.rows(.rotation)
        async let sessions: [SessionRecord] = rest.rows(.recentSessions)
        async let jobs: [JobRecord] = rest.rows(.recentJobs)
        async let lastCheckin: [JobRecord] = rest.rows(.lastCheckin)
        async let availability = rest.availability(overlapping: today...today)
        async let volume: [WeeklyVolumeRow] = rest.rows(.weeklyVolume(weekStart: today.isoWeekStart))
        async let bodyMetrics: [BodyMetricRow] = rest.rows(.recentBodyMetrics)
        async let bodyTrend: [BodyTrendRow] = rest.rows(.bodyTrend)
        async let trainingRate: [TrainingRateRow] = rest.rows(.trainingRate)

        var data = TrainingData()
        data.userID = token.userID
        data.rules = try await rules?.body
        data.exercises = try await exercises
        data.activeBlock = try await blocks.first
        data.liftState = try await liftState
        data.sessions = try await sessions
        data.jobs = try await jobs
        data.rotation = (try? await rotation)?.first
        data.jobs += (try? await lastCheckin) ?? []
        data.availability = (try? await availability) ?? []
        data.weeklyVolume = (try? await volume) ?? []
        data.bodyMetrics = (try? await bodyMetrics) ?? []
        data.bodyTrend = (try? await bodyTrend) ?? []
        data.trainingRate = (try? await trainingRate)?.first

        if let block = data.activeBlock {
            data.days = try await rest.rows(.blockDays(blockID: block.id))
            if !data.days.isEmpty {
                data.slots = try await rest.rows(.blockSlots(dayIDs: data.days.map(\.id)))
            }
        }
        return data
    }

    func loadSession(_ session: SessionRecord) async throws -> SessionDetail {
        let token = try await tokenProvider()
        return try await makeREST(token.accessToken).sessionDetail(session)
    }

    func loadLiftHistory(exerciseID: String) async throws -> [LiftHistoryRow] {
        let token = try await tokenProvider()
        return try await makeREST(token.accessToken).rows(.liftHistory(exerciseID: exerciseID))
    }

    func writer() async throws -> TrainingWriter {
        let token = try await tokenProvider()
        let rest = makeREST(token.accessToken)
        return TrainingWriter(userID: token.userID) { try await rest.perform($0) }
    }
}

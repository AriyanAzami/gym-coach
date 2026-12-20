import Foundation
import GymCoachCore
import Observation

struct LoggedLift: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let perHand: Bool
}

@MainActor
@Observable
final class ProgressModel {
    enum Section: String, CaseIterable, Identifiable {
        case lifts
        case volume
        case body
        case history

        var id: String { rawValue }

        var title: String {
            switch self {
            case .lifts: "Lifts"
            case .volume: "Volume"
            case .body: "Body"
            case .history: "History"
            }
        }
    }

    enum HistoryFilter: String, CaseIterable, Identifiable {
        case all
        case strength

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "All workouts"
            case .strength: "Strength"
            }
        }
    }

    static let workoutHistoryDays = 90

    let store: TrainingStore
    private let health: (any HealthSource)?

    var section: Section = .lifts
    var selectedExerciseID: String?
    var liftRange: LiftRange = .all
    var liftMetric: LiftMetric = .topLoad
    private(set) var isLoadingLift = false
    private(set) var liftError: String?

    var bodyRange: BodyRange = .all
    var showLinearTrend = false
    var showAverage = false
    private var chosenBodyUnit: WeightUnit?

    var historyFilter: HistoryFilter = .all
    private var rawWorkouts: [HealthWorkout] = []
    private(set) var isLoadingHistory = false
    private(set) var hasLoadedHistory = false
    private(set) var historyError: String?
    private(set) var mayLackHealthAccess = false
    private var hasRequestedHealthAccess = false

    private(set) var workoutHeartRates: [UUID: [HeartRateReading]] = [:]
    private(set) var loadingHeartRates: Set<UUID> = []

    init(store: TrainingStore, health: (any HealthSource)?) {
        self.store = store
        self.health = health
    }

    var isHealthAvailable: Bool {
        health?.isAvailable == true
    }

    var bodyUnit: WeightUnit {
        get {
            if let chosenBodyUnit { return chosenBodyUnit }
            if case .string(let raw)? = store.data?.rules?["units"]?["body"],
               let unit = WeightUnit(rawValue: raw) {
                return unit
            }
            return .kg
        }
        set {
            chosenBodyUnit = newValue
        }
    }

    var trainingRatePerWeek: Double? {
        store.data?.trainingRate?.perWeek4w
    }

    var loggedLifts: [LoggedLift] {
        guard let data = store.data else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: data.exercises.map { ($0.id, $0) })
        return data.liftState
            .filter { $0.lastDate != nil }
            .map { state in
                let ex = byID[state.exerciseId]
                return LoggedLift(
                    id: state.exerciseId,
                    name: ex?.name ?? "Unknown exercise",
                    perHand: ex?.loadMode == .perHand
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var activeLift: LoggedLift? {
        let lifts = loggedLifts
        if let selectedExerciseID, let found = lifts.first(where: { $0.id == selectedExerciseID }) {
            return found
        }
        return lifts.first
    }

    var liftSummary: LiftSeriesSummary {
        guard let active = activeLift,
              let rows = store.liftHistory[active.id] else { return .empty }
        let fallbackUnit: WeightUnit
        if case .string(let raw)? = store.data?.rules?["units"]?["weight"],
           let unit = WeightUnit(rawValue: raw) {
            fallbackUnit = unit
        } else {
            fallbackUnit = .kg
        }
        return LiftChartBuilder.summarize(
            rows: rows,
            range: liftRange,
            today: store.today,
            fallbackUnit: fallbackUnit,
            engine: store.engine
        )
    }

    var hasLoadedActiveLift: Bool {
        guard let active = activeLift else { return true }
        return store.liftHistory[active.id] != nil
    }

    var volumeItems: [WeeklyVolumeItem] {
        guard let data = store.data else { return [] }
        return VolumeSummaryBuilder.build(
            weeklyVolume: data.weeklyVolume,
            rules: data.rules,
            engine: store.engine,
            today: store.today
        )
    }

    var bodyData: BodyChartData {
        let data = store.data
        return BodyTrendBuilder.build(
            bodyMetrics: data?.bodyMetrics ?? [],
            bodyTrend: data?.bodyTrend ?? [],
            rules: data?.rules,
            engine: store.engine,
            unit: bodyUnit,
            range: bodyRange,
            today: store.today
        )
    }

    var allHistoryItems: [WorkoutHistoryItem] {
        let sessions = store.data?.sessions ?? []
        let days = store.data?.days ?? []
        return WorkoutHistoryMapper.map(
            workouts: rawWorkouts,
            sessions: sessions,
            days: days,
            timeZone: store.timeZone
        )
    }

    var filteredHistoryItems: [WorkoutHistoryItem] {
        switch historyFilter {
        case .all: allHistoryItems
        case .strength: allHistoryItems.filter(\.workout.isStrength)
        }
    }

    func appear() async {
        if store.data == nil {
            await store.load()
        }
        await loadCurrentSection()
    }

    func refresh() async {
        await store.load()
        switch section {
        case .lifts:
            if let id = activeLift?.id {
                await loadLift(id, force: true)
            }
        case .volume, .body:
            break
        case .history:
            await loadWorkoutHistory(force: true)
        }
    }

    func loadCurrentSection() async {
        switch section {
        case .lifts:
            if let id = activeLift?.id {
                await loadLift(id)
            }
        case .volume, .body:
            break
        case .history:
            if !hasLoadedHistory {
                await loadWorkoutHistory()
            }
        }
    }

    func selectLift(_ id: String) async {
        selectedExerciseID = id
        await loadLift(id)
    }

    func loadLift(_ exerciseID: String, force: Bool = false) async {
        if !force, store.liftHistory[exerciseID] != nil {
            liftError = nil
            return
        }
        isLoadingLift = true
        liftError = nil
        defer { isLoadingLift = false }
        do {
            _ = try await store.loadLiftHistory(exerciseID: exerciseID, force: force)
        } catch {
            liftError = ErrorText.message(for: error)
        }
    }

    func loadWorkoutHistory(force: Bool = false) async {
        guard let health, health.isAvailable else {
            hasLoadedHistory = true
            return
        }
        if isLoadingHistory { return }
        if !force, hasLoadedHistory { return }

        isLoadingHistory = true
        historyError = nil
        mayLackHealthAccess = false
        defer { isLoadingHistory = false }

        do {
            if !hasRequestedHealthAccess {
                try await health.requestAuthorization()
                hasRequestedHealthAccess = true
            }
            let now = store.now()
            let start = store.today.adding(days: -Self.workoutHistoryDays).startOfDay(in: store.timeZone)
            rawWorkouts = try await health.workouts(from: start, to: now)
            hasLoadedHistory = true
            mayLackHealthAccess = rawWorkouts.isEmpty
        } catch {
            historyError = ErrorText.message(for: error)
            hasLoadedHistory = true
        }
    }

    func loadHeartRates(for workout: HealthWorkout) async {
        guard let health, health.isAvailable else { return }
        guard workoutHeartRates[workout.id] == nil, !loadingHeartRates.contains(workout.id) else { return }
        loadingHeartRates.insert(workout.id)
        defer { loadingHeartRates.remove(workout.id) }
        do {
            if !hasRequestedHealthAccess {
                try await health.requestAuthorization()
                hasRequestedHealthAccess = true
            }
            let readings = try await health.heartRates(from: workout.start, to: workout.end)
            workoutHeartRates[workout.id] = readings
        } catch {
            workoutHeartRates[workout.id] = []
        }
    }

    func fetchSessionDetail(_ session: SessionRecord) async throws -> SessionDetail {
        try await store.fetchSessionDetail(session)
    }

    func exerciseName(_ exerciseID: String) -> String {
        store.data?.exercise(exerciseID)?.name ?? "Unknown exercise"
    }

    func isPerHand(_ exerciseID: String) -> Bool {
        store.data?.exercise(exerciseID)?.loadMode == .perHand
    }
}

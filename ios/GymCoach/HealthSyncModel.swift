import Foundation
import GymCoachCore
import Observation

@MainActor
@Observable
final class HealthSyncModel {
    static let daysRange = 1...365

    var days = 30
    private(set) var unit: WeightUnit? = nil
    private(set) var plan: WeighInPlan? = nil
    private(set) var workout: StrengthWorkout? = nil
    private(set) var hasSearchedWorkout = false
    private(set) var isWorking = false
    private(set) var message: String? = nil

    private let source: any HealthSource
    private let tokenProvider: @MainActor () async throws -> SessionToken
    private let makeREST: @MainActor (String) -> SupabaseREST
    private let webAppURL: URL
    private let openInWebView: @MainActor (URL) -> Void
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone

    init(
        source: any HealthSource,
        tokenProvider: @escaping @MainActor () async throws -> SessionToken,
        makeREST: @escaping @MainActor (String) -> SupabaseREST,
        webAppURL: URL,
        openInWebView: @escaping @MainActor (URL) -> Void,
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current
    ) {
        self.source = source
        self.tokenProvider = tokenProvider
        self.makeREST = makeREST
        self.webAppURL = webAppURL
        self.openInWebView = openInWebView
        self.now = now
        self.timeZone = timeZone
    }

    var isAvailable: Bool { source.isAvailable }

    /// Converted with Foundation's unit factors and rounded to hundredths, which
    /// removes the floating-point noise of HealthKit's kilogram storage without
    /// dropping any precision a scale reports.
    nonisolated static func weightSamples(_ readings: [BodyMassReading], unit: WeightUnit, timeZone: TimeZone) -> [WeightSample] {
        let target: UnitMass = unit == .kg ? .kilograms : .pounds
        return readings.map { reading in
            let value = Measurement(value: reading.kilograms, unit: UnitMass.kilograms).converted(to: target).value
            return WeightSample(recordedAt: reading.recordedAt, value: (value * 100).rounded() / 100, unit: unit, timeZone: timeZone)
        }
    }

    func requestAccess() async {
        guard source.isAvailable else { return }
        do {
            try await source.requestAuthorization()
        } catch {
            message = ErrorText.message(for: error)
        }
    }

    /// Compares the last `days` days of Health weigh-ins with `body_metrics`.
    /// Nothing is written here.
    func checkWeighIns() async {
        isWorking = true
        defer { isWorking = false }
        message = nil
        plan = nil

        let today = LocalDate(now(), timeZone: timeZone)
        let first = today.adding(days: 1 - max(days, 1))
        do {
            let unit = try await source.preferredWeightUnit()
            let readings = try await source.bodyMass(from: first.startOfDay(in: timeZone), to: now())
            let samples = WeighIns.latestPerDay(Self.weightSamples(readings, unit: unit, timeZone: timeZone))
            let token = try await tokenProvider()
            let existing = try await makeREST(token.accessToken).bodyMetrics(from: first, to: today)
            self.unit = unit
            plan = WeighIns.newWeighIns(read: samples, existing: existing)
            if samples.isEmpty {
                message = "No weigh-ins in Health for these days."
            }
        } catch {
            message = ErrorText.message(for: error)
        }
    }

    /// Inserts only the dates with no weigh-in yet; disagreements are never written.
    func saveNewWeighIns() async {
        guard let plan, !plan.add.isEmpty, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        message = nil

        do {
            let token = try await tokenProvider()
            let saved = try await makeREST(token.accessToken).insertBodyMetrics(plan.add.map { BodyMetricInsert($0) })
            self.plan = nil
            message = saved.count == 1 ? "Saved 1 weigh-in." : "Saved \(saved.count) weigh-ins."
        } catch {
            message = ErrorText.message(for: error)
        }
    }

    func findLatestWorkout() async {
        isWorking = true
        defer { isWorking = false }
        message = nil

        do {
            workout = try await source.latestStrengthWorkout(since: now().addingTimeInterval(-24 * 60 * 60))
            hasSearchedWorkout = true
        } catch {
            workout = nil
            message = ErrorText.message(for: error)
        }
    }

    func sendToFinishSession() {
        guard let summary = workout?.summary,
              let url = WorkoutPrefill.url(base: webAppURL, summary: summary)
        else { return }
        openInWebView(url)
    }
}

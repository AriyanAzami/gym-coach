import Foundation
import GymCoachCore
import Observation

/// A Health reading for a date already logged in another unit. It is neither
/// compared nor written.
struct UnitMismatch: Hashable, Sendable {
    let date: LocalDate
    let stored: Double?
    let storedUnit: WeightUnit
    let read: Double
    let readUnit: WeightUnit
}

/// `WeighIns.newWeighIns` over the checked dates, with the dates logged in
/// another unit taken out of `alreadyLogged` so they are not mistaken for
/// matches.
struct WeighInReview: Hashable, Sendable {
    let range: ClosedRange<LocalDate>
    let add: [WeightSample]
    let alreadyLogged: [WeightSample]
    let disagree: [WeighInDisagreement]
    let differentUnit: [UnitMismatch]

    init(range: ClosedRange<LocalDate>, read: [WeightSample], existing: [BodyMetricRow]) {
        let plan = WeighIns.newWeighIns(read: read, existing: existing)
        var storedByDate: [LocalDate: BodyMetricRow] = [:]
        for row in existing { storedByDate[row.date] = row }

        var logged: [WeightSample] = []
        var mismatched: [UnitMismatch] = []
        for sample in plan.alreadyLogged {
            if let row = storedByDate[sample.date], let storedUnit = row.unit, storedUnit != sample.unit {
                mismatched.append(UnitMismatch(date: sample.date, stored: row.weight, storedUnit: storedUnit, read: sample.value, readUnit: sample.unit))
            } else {
                logged.append(sample)
            }
        }
        self.range = range
        add = plan.add
        alreadyLogged = logged
        disagree = plan.disagree
        differentUnit = mismatched
    }
}

@MainActor
@Observable
final class HealthSyncModel {
    static let daysRange = 1...365

    var days = 30
    private(set) var unit: WeightUnit? = nil
    private(set) var plan: WeighInReview? = nil
    private(set) var workout: StrengthWorkout? = nil
    private(set) var hasSearchedWorkout = false
    private(set) var isWorking = false
    private(set) var message: String? = nil
    private(set) var errorMessage: String? = nil
    private(set) var offersWebReload = false
    /// HealthKit hides denied read access by returning nothing, so an empty
    /// result is the only hint that access is off.
    private(set) var mayLackHealthAccess = false
    private var hasRequestedAccess = false

    private let source: any HealthSource
    private let tokenProvider: @MainActor () async throws -> SessionToken
    private let makeREST: @MainActor (String) -> SupabaseREST
    private let webAppURL: URL
    private let openInWebView: @MainActor (URL) -> Void
    private let reloadWeb: @MainActor () -> Void
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone

    init(
        source: any HealthSource,
        tokenProvider: @escaping @MainActor () async throws -> SessionToken,
        makeREST: @escaping @MainActor (String) -> SupabaseREST,
        webAppURL: URL,
        openInWebView: @escaping @MainActor (URL) -> Void,
        reloadWebApp: @escaping @MainActor () -> Void = {},
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .autoupdatingCurrent
    ) {
        self.source = source
        self.tokenProvider = tokenProvider
        self.makeREST = makeREST
        self.webAppURL = webAppURL
        self.openInWebView = openInWebView
        self.reloadWeb = reloadWebApp
        self.now = now
        self.timeZone = timeZone
    }

    var isAvailable: Bool { source.isAvailable }

    /// Local midnight at the start of yesterday, so a workout late last night
    /// is found however early it is now.
    var workoutSearchStart: Date {
        LocalDate(now(), timeZone: timeZone).adding(days: -1).startOfDay(in: timeZone)
    }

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
        clearMessages()
        do {
            try await source.requestAuthorization()
            hasRequestedAccess = true
        } catch {
            show(error)
        }
    }

    func reloadWebApp() {
        offersWebReload = false
        errorMessage = nil
        reloadWeb()
    }

    /// Compares the last `days` days of Health weigh-ins with `body_metrics`.
    /// Nothing is written here.
    func checkWeighIns() async {
        isWorking = true
        defer { isWorking = false }
        clearMessages()
        plan = nil

        let today = LocalDate(now(), timeZone: timeZone)
        let first = today.adding(days: 1 - max(days, 1))
        do {
            try await requestAccessOnce()
            let unit = try await source.preferredWeightUnit()
            let readings = try await source.bodyMass(from: first.startOfDay(in: timeZone), to: now())
            let samples = WeighIns.latestPerDay(Self.weightSamples(readings, unit: unit, timeZone: timeZone))
            let token = try await tokenProvider()
            let existing = try await makeREST(token.accessToken).bodyMetrics(from: first, to: today)
            self.unit = unit
            plan = WeighInReview(range: first...today, read: samples, existing: existing)
            if samples.isEmpty {
                message = "No weigh-ins in Health for these days. If you expected some, Health access for Gym Coach may be off."
                mayLackHealthAccess = true
            }
        } catch {
            show(error)
        }
    }

    /// Inserts only the dates with no weigh-in yet; disagreements are never
    /// written. The stored rows are read again first, so a date logged since
    /// the check (on the web app, or by an earlier tap) is skipped.
    func saveNewWeighIns() async {
        guard let plan, !plan.add.isEmpty, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        clearMessages()

        do {
            let token = try await tokenProvider()
            let rest = makeREST(token.accessToken)
            let fresh = try await rest.bodyMetrics(from: plan.range.lowerBound, to: plan.range.upperBound)
            let stillNew = WeighIns.newWeighIns(read: plan.add, existing: fresh).add
            if !stillNew.isEmpty {
                _ = try await rest.insertBodyMetrics(stillNew.map { BodyMetricInsert($0) })
            }
            self.plan = nil
            message = Self.savedText(saved: stillNew.count, skipped: plan.add.count - stillNew.count)
            if !stillNew.isEmpty { reloadWeb() }
        } catch {
            show(error)
        }
    }

    func findLatestWorkout() async {
        isWorking = true
        defer { isWorking = false }
        clearMessages()
        workout = nil
        hasSearchedWorkout = false

        do {
            try await requestAccessOnce()
            workout = try await source.latestStrengthWorkout(since: workoutSearchStart)
            hasSearchedWorkout = true
            if workout == nil {
                message = "No strength workout since yesterday. If you expected one, Health access for Gym Coach may be off."
                mayLackHealthAccess = true
            }
        } catch {
            show(error)
        }
    }

    /// Returns whether the web app was opened, so the sheet stays up to show
    /// the error when it was not.
    @discardableResult
    func sendToFinishSession() -> Bool {
        guard let summary = workout?.summary else { return false }
        guard let url = WorkoutPrefill.url(base: webAppURL, summary: summary) else {
            errorMessage = "Could not build the link to the web app's Finish Session form."
            return false
        }
        openInWebView(url)
        return true
    }

    private func requestAccessOnce() async throws {
        guard !hasRequestedAccess else { return }
        try await source.requestAuthorization()
        hasRequestedAccess = true
    }

    private func clearMessages() {
        message = nil
        errorMessage = nil
        offersWebReload = false
        mayLackHealthAccess = false
    }

    private func show(_ error: any Error) {
        errorMessage = ErrorText.message(for: error)
        offersWebReload = ErrorText.offersWebReload(error)
    }

    private static func savedText(saved: Int, skipped: Int) -> String {
        let savedPart = saved == 1 ? "Saved 1 weigh-in." : "Saved \(saved) weigh-ins."
        switch skipped {
        case 0: return savedPart
        case 1: return "\(savedPart) 1 skipped because it was logged meanwhile."
        default: return "\(savedPart) \(skipped) skipped because they were logged meanwhile."
        }
    }
}

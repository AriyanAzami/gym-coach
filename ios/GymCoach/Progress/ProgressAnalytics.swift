import Foundation
import GymCoachCore

/// Unit conversion through `toUnit` in `app/js/engine.js`, so a chart never
/// disagrees with the web app about a pound. Without an engine only values
/// already in the wanted unit pass.
enum WeightConverter {
    static func toUnit(_ value: Double, from: WeightUnit, to: WeightUnit, engine: CoachEngine?) -> Double? {
        if from == to { return value }
        guard let engine else { return nil }
        return try? engine.toUnit(value, from: from, to: to)
    }
}

enum LiftRange: String, CaseIterable, Identifiable, Sendable {
    case weeks8 = "8w"
    case weeks16 = "16w"
    case months6 = "6m"
    case all = "all"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .weeks8: "8W"
        case .weeks16: "16W"
        case .months6: "6M"
        case .all: "All"
        }
    }

    var days: Int? {
        switch self {
        case .weeks8: 56
        case .weeks16: 112
        case .months6: 182
        case .all: nil
        }
    }
}

enum LiftMetric: String, CaseIterable, Identifiable, Sendable {
    case topLoad
    case estimated1RM

    var id: String { rawValue }

    var label: String {
        switch self {
        case .topLoad: "Top load"
        case .estimated1RM: "Est. 1RM"
        }
    }
}

struct LiftExposure: Identifiable, Hashable, Sendable {
    let sessionID: String
    let date: LocalDate
    let topWeight: Double
    let unit: WeightUnit
    let estimated1RM: Double?
    let reps: [Int]

    var id: String { sessionID }

    func value(for metric: LiftMetric) -> Double? {
        switch metric {
        case .topLoad: topWeight
        case .estimated1RM: estimated1RM
        }
    }
}

struct LiftSeriesSummary: Equatable, Sendable {
    let exposures: [LiftExposure]
    let unit: WeightUnit?
    let latest: LiftExposure?
    let bestWeight: Double?
    let bestEstimated1RM: Double?
    let weightDelta: Double?
    let estimated1RMDelta: Double?

    static let empty = LiftSeriesSummary(
        exposures: [],
        unit: nil,
        latest: nil,
        bestWeight: nil,
        bestEstimated1RM: nil,
        weightDelta: nil,
        estimated1RMDelta: nil
    )
}

enum LiftChartBuilder {
    /// The engine's `estimatedOneRepMax`: the same Epley estimate the web app
    /// would show, nil for a non-positive load or reps.
    static func estimated1RM(weight: Double, reps: Int, engine: CoachEngine?) -> Double? {
        guard let engine, weight.isFinite, weight > 0, reps > 0 else { return nil }
        return try? engine.estimatedOneRepMax(load: weight, reps: reps)
    }

    /// Groups per-set `lift_history` rows into one exposure per session, sorted
    /// oldest first, matching `exposures()` in `app/js/screens-progress.js` and
    /// adding Epley estimated 1RM.
    static func exposures(from rows: [LiftHistoryRow], fallbackUnit: WeightUnit = .kg, engine: CoachEngine?) -> [LiftExposure] {
        guard !rows.isEmpty else { return [] }
        let sortedRows = rows.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            if $0.sessionID != $1.sessionID { return $0.sessionID < $1.sessionID }
            return $0.setNo < $1.setNo
        }
        let targetUnit = sortedRows.last(where: { $0.unit != nil })?.unit ?? fallbackUnit

        var grouped: [String: [LiftHistoryRow]] = [:]
        for row in sortedRows {
            grouped[row.sessionID, default: []].append(row)
        }

        var result: [LiftExposure] = []
        result.reserveCapacity(grouped.count)

        for (sessionID, sessionRows) in grouped {
            guard let date = sessionRows.first?.date else { continue }
            var topWeight: Double?
            var fullE1RMs: [Double] = []
            var anyE1RMs: [Double] = []
            var repsList: [Int] = []

            for row in sessionRows.sorted(by: { $0.setNo < $1.setNo }) {
                if let r = row.reps { repsList.append(r) }
                guard let rawWeight = row.weight, rawWeight.isFinite else { continue }
                let rowUnit = row.unit ?? targetUnit
                guard let converted = WeightConverter.toUnit(rawWeight, from: rowUnit, to: targetUnit, engine: engine) else { continue }
                if let current = topWeight {
                    topWeight = max(current, converted)
                } else {
                    topWeight = converted
                }
                if let r = row.reps, let e1rm = estimated1RM(weight: converted, reps: r, engine: engine) {
                    anyE1RMs.append(e1rm)
                    if !row.partial {
                        fullE1RMs.append(e1rm)
                    }
                }
            }

            guard let topWeight else { continue }
            let bestE1RM = fullE1RMs.max() ?? anyE1RMs.max()
            result.append(LiftExposure(
                sessionID: sessionID,
                date: date,
                topWeight: topWeight,
                unit: targetUnit,
                estimated1RM: bestE1RM,
                reps: repsList
            ))
        }

        return result.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            return $0.sessionID < $1.sessionID
        }
    }

    static func summarize(
        rows: [LiftHistoryRow],
        range: LiftRange,
        today: LocalDate,
        fallbackUnit: WeightUnit = .kg,
        engine: CoachEngine?
    ) -> LiftSeriesSummary {
        let all = exposures(from: rows, fallbackUnit: fallbackUnit, engine: engine)
        let shown: [LiftExposure]
        if let days = range.days {
            let cutoff = today.adding(days: -days)
            shown = all.filter { $0.date >= cutoff }
        } else {
            shown = all
        }
        guard let first = shown.first, let last = shown.last else { return .empty }
        let bestWeight = shown.map(\.topWeight).max()
        let bestE1RM = shown.compactMap(\.estimated1RM).max()
        let weightDelta: Double? = shown.count > 1
            ? ((last.topWeight - first.topWeight) * 10).rounded() / 10
            : nil
        let e1rmPoints = shown.compactMap(\.estimated1RM)
        let e1rmDelta: Double?
        if e1rmPoints.count > 1, let firstE = e1rmPoints.first, let lastE = e1rmPoints.last {
            e1rmDelta = ((lastE - firstE) * 10).rounded() / 10
        } else {
            e1rmDelta = nil
        }
        return LiftSeriesSummary(
            exposures: shown,
            unit: last.unit,
            latest: last,
            bestWeight: bestWeight,
            bestEstimated1RM: bestE1RM,
            weightDelta: weightDelta,
            estimated1RMDelta: e1rmDelta
        )
    }
}

struct WeeklyVolumeItem: Identifiable, Equatable, Sendable {
    let muscle: String
    let directSets: Double?
    let totalSets: Double
    let target: Double?
    let shortBy: Double

    var id: String { muscle }
    var isMet: Bool { shortBy <= 0 }
}

enum VolumeSummaryBuilder {
    /// Delegates target lookup and muscle priority order to `engine.volumeVsTarget`,
    /// so Swift never holds a volume constant.
    static func build(
        weeklyVolume: [WeeklyVolumeRow],
        rules: JSONValue?,
        engine: CoachEngine?,
        today: LocalDate
    ) -> [WeeklyVolumeItem] {
        guard let rules, let engine else { return [] }
        let week = weeklyVolume.filter { $0.weekStart == today.isoWeekStart }
        guard let rows = try? engine.volumeVsTarget(weeklyVolume: week, rules: rules) else { return [] }
        var directByMuscle: [String: Double] = [:]
        for row in week {
            if let direct = row.directSets {
                directByMuscle[row.muscle] = direct
            }
        }
        return rows.map { row in
            WeeklyVolumeItem(
                muscle: row.muscle,
                directSets: directByMuscle[row.muscle],
                totalSets: row.sets,
                target: row.target,
                shortBy: row.shortBy ?? 0
            )
        }
    }
}

enum BodyRange: String, CaseIterable, Identifiable, Sendable {
    case week1 = "1w"
    case month1 = "1m"
    case months3 = "3m"
    case months6 = "6m"
    case year1 = "1y"
    case all = "all"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .week1: "1W"
        case .month1: "1M"
        case .months3: "3M"
        case .months6: "6M"
        case .year1: "1Y"
        case .all: "All"
        }
    }

    var accessibleLabel: String {
        switch self {
        case .week1: "1 week"
        case .month1: "1 month"
        case .months3: "3 months"
        case .months6: "6 months"
        case .year1: "1 year"
        case .all: "All time"
        }
    }

    var days: Int? {
        switch self {
        case .week1: 7
        case .month1: 30
        case .months3: 91
        case .months6: 182
        case .year1: 365
        case .all: nil
        }
    }
}

struct BodyWeightPoint: Identifiable, Hashable, Sendable {
    let date: LocalDate
    let value: Double
    let smoothed: Double?

    var id: LocalDate { date }

    init(date: LocalDate, value: Double, smoothed: Double? = nil) {
        self.date = date
        self.value = value
        self.smoothed = smoothed
    }
}

struct LinearTrendSegment: Equatable, Sendable {
    let startDate: LocalDate
    let startValue: Double
    let endDate: LocalDate
    let endValue: Double
    let slopePerWeek: Double
}

struct BodyChartData: Equatable, Sendable {
    let unit: WeightUnit
    let points: [BodyWeightPoint]
    let latest: BodyWeightPoint?
    let linearTrend: LinearTrendSegment?
    let average: Double?
    let status: CoachEngine.BodyStatus?
    let rateInDisplayUnit: Double?
    let hasAnyData: Bool
}

enum BodyTrendBuilder {
    private static let epoch = LocalDate("1970-01-01")!

    /// Port of `weightPoints()` in `app/js/screens-progress.js`: one reading per
    /// logged day in `unit`, oldest first, falling back to `body_trend` weekly
    /// averages when no individual weigh-ins are loaded.
    static func weightPoints(
        bodyMetrics: [BodyMetricRow],
        bodyTrend: [BodyTrendRow],
        unit: WeightUnit,
        engine: CoachEngine?
    ) -> [BodyWeightPoint] {
        var seen: Set<LocalDate> = []
        var logged: [BodyWeightPoint] = []
        for row in bodyMetrics {
            guard let weight = row.weight, weight.isFinite, let rowUnit = row.unit else { continue }
            guard seen.insert(row.date).inserted else { continue }
            guard let converted = WeightConverter.toUnit(weight, from: rowUnit, to: unit, engine: engine) else { continue }
            logged.append(BodyWeightPoint(date: row.date, value: converted))
        }
        let source: [BodyWeightPoint]
        if !logged.isEmpty {
            source = logged
        } else {
            source = bodyTrend.compactMap { row in
                guard let avg = row.avgWeight, avg.isFinite else { return nil }
                let rowUnit = row.unit ?? .kg
                guard let converted = WeightConverter.toUnit(avg, from: rowUnit, to: unit, engine: engine) else { return nil }
                return BodyWeightPoint(date: row.weekStart, value: converted)
            }
        }
        return source.sorted { $0.date < $1.date }
    }

    /// Trailing calendar-day rolling mean over `[date - (windowDays - 1), date]`,
    /// smoothing daily weigh-in noise without inventing data across long gaps.
    static func smoothed(points: [BodyWeightPoint], windowDays: Int = 7) -> [BodyWeightPoint] {
        guard !points.isEmpty else { return [] }
        let span = max(windowDays, 1) - 1
        var out: [BodyWeightPoint] = []
        out.reserveCapacity(points.count)
        var left = 0
        var runningSum = 0.0
        for right in points.indices {
            runningSum += points[right].value
            let cutoff = points[right].date.adding(days: -span)
            while left < right && points[left].date < cutoff {
                runningSum -= points[left].value
                left += 1
            }
            let count = right - left + 1
            let mean = ((runningSum / Double(count)) * 100).rounded() / 100
            out.append(BodyWeightPoint(date: points[right].date, value: points[right].value, smoothed: mean))
        }
        return out
    }

    /// Ordinary least-squares trend line by calendar day, matching `weightChart`
    /// (`trend: true`) in `app/js/charts.js`.
    static func linearTrend(points: [BodyWeightPoint]) -> LinearTrendSegment? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let days = points.map { Double(epoch.days(until: $0.date)) }
        let dayRange = days[days.count - 1] - days[0]
        guard dayRange > 0 else { return nil }

        let n = Double(points.count)
        let mx = days.reduce(0, +) / n
        let my = points.reduce(0) { $0 + $1.value } / n
        var sxx = 0.0
        var sxy = 0.0
        for i in points.indices {
            let dx = days[i] - mx
            sxx += dx * dx
            sxy += dx * (points[i].value - my)
        }
        guard sxx > 0 else { return nil }
        let slope = sxy / sxx
        let startY = my + slope * (days[0] - mx)
        let endY = my + slope * (days[days.count - 1] - mx)
        return LinearTrendSegment(
            startDate: first.date,
            startValue: startY,
            endDate: last.date,
            endValue: endY,
            slopePerWeek: slope * 7
        )
    }

    /// Arithmetic mean of the shown points, matching `weightChart` (`average: true`).
    static func average(points: [BodyWeightPoint]) -> Double? {
        guard !points.isEmpty else { return nil }
        let sum = points.reduce(0) { $0 + $1.value }
        return sum / Double(points.count)
    }

    static func build(
        bodyMetrics: [BodyMetricRow],
        bodyTrend: [BodyTrendRow],
        rules: JSONValue?,
        engine: CoachEngine?,
        unit: WeightUnit,
        range: BodyRange,
        today: LocalDate
    ) -> BodyChartData {
        let all = smoothed(points: weightPoints(bodyMetrics: bodyMetrics, bodyTrend: bodyTrend, unit: unit, engine: engine))
        let shown: [BodyWeightPoint]
        if let days = range.days {
            let cutoff = today.adding(days: -days)
            shown = all.filter { $0.date >= cutoff }
        } else {
            shown = all
        }
        let status: CoachEngine.BodyStatus?
        if let rules, let engine, !bodyTrend.isEmpty {
            status = try? engine.bodyStatus(bodyTrend: bodyTrend, rules: rules)
        } else {
            status = nil
        }
        let rateInUnit: Double? = status?.rateKgPerWeek.flatMap { WeightConverter.toUnit($0, from: .kg, to: unit, engine: engine) }
        return BodyChartData(
            unit: unit,
            points: shown,
            latest: all.last,
            linearTrend: linearTrend(points: shown),
            average: average(points: shown),
            status: status,
            rateInDisplayUnit: rateInUnit,
            hasAnyData: !all.isEmpty || !bodyTrend.isEmpty
        )
    }
}

struct WorkoutHistoryItem: Identifiable, Hashable, Sendable {
    let workout: HealthWorkout
    let localDate: LocalDate
    let matchingSession: SessionRecord?
    let matchingSessionTitle: String?

    var id: UUID { workout.id }
}

enum WorkoutHistoryMapper {
    private static func rank(_ session: SessionRecord) -> Int {
        if session.kind == "rest" { return 2 }
        switch session.status {
        case "done": return 0
        case "partial": return 1
        case "planned": return 3
        case "skipped": return 4
        default: return 5
        }
    }

    /// Picks the same-day Gym Coach training session for an Apple Watch workout,
    /// mirroring `sessionForDate` ranking in `app/js/screens-progress.js` and
    /// breaking ties by closest start timestamp.
    static func matchingSession(
        for workout: HealthWorkout,
        sessions: [SessionRecord],
        timeZone: TimeZone
    ) -> SessionRecord? {
        let startDay = LocalDate(workout.start, timeZone: timeZone)
        let sameDay = sessions.filter {
            $0.date == startDay && $0.kind == "training" && $0.status != "skipped"
        }
        return sameDay.min { lhs, rhs in
            let lr = rank(lhs)
            let rr = rank(rhs)
            if lr != rr { return lr < rr }
            let ld = Timestamp.parse(lhs.createdAt).map { abs($0.timeIntervalSince(workout.start)) } ?? .infinity
            let rd = Timestamp.parse(rhs.createdAt).map { abs($0.timeIntervalSince(workout.start)) } ?? .infinity
            if ld != rd { return ld < rd }
            return lhs.id < rhs.id
        }
    }

    static func sessionTitle(_ session: SessionRecord, days: [CoachEngine.Day]) -> String {
        if let dayIndex = session.dayIndex,
           let matchedDay = days.first(where: { $0.dayIndex == dayIndex }),
           let name = matchedDay.name, !name.isEmpty {
            return name
        }
        if let dayIndex = session.dayIndex {
            return "Day \(dayIndex + 1)"
        }
        return "Training Session"
    }

    static func map(
        workouts: [HealthWorkout],
        sessions: [SessionRecord],
        days: [CoachEngine.Day],
        timeZone: TimeZone
    ) -> [WorkoutHistoryItem] {
        workouts
            .sorted { $0.end > $1.end }
            .map { workout in
                let date = LocalDate(workout.start, timeZone: timeZone)
                let matched = matchingSession(for: workout, sessions: sessions, timeZone: timeZone)
                let title = matched.map { sessionTitle($0, days: days) }
                return WorkoutHistoryItem(
                    workout: workout,
                    localDate: date,
                    matchingSession: matched,
                    matchingSessionTitle: title
                )
            }
    }

    static func heartRateStats(
        workout: HealthWorkout,
        samples: [HeartRateReading]
    ) -> (avg: Double?, max: Double?, min: Double?) {
        let valid = samples.map(\.bpm).filter { $0.isFinite && $0 > 0 }
        if !valid.isEmpty {
            let avg = valid.reduce(0, +) / Double(valid.count)
            return (avg: avg, max: valid.max(), min: valid.min())
        }
        return (avg: workout.avgHeartRate, max: workout.maxHeartRate, min: nil)
    }
}

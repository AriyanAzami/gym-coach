import Foundation

/// A finished workout as the watch or HealthKit reports it, before rounding.
public struct WorkoutSummary: Hashable, Sendable, Codable {
    public var durationMin: Double?
    public var activeCalories: Double?
    public var totalCalories: Double?
    public var avgHR: Double?
    public var peakHR: Double?
    /// The watch's single post-workout effort rating, stored in `sessions.effort_1_10`.
    public var effort1to10: Double?
    /// Minutes per heart-rate zone, keyed 1 to 5.
    public var zoneMinutes: [Int: Int]

    public init(
        durationMin: Double? = nil,
        activeCalories: Double? = nil,
        totalCalories: Double? = nil,
        avgHR: Double? = nil,
        peakHR: Double? = nil,
        effort1to10: Double? = nil,
        zoneMinutes: [Int: Int] = [:]
    ) {
        self.durationMin = durationMin
        self.activeCalories = activeCalories
        self.totalCalories = totalCalories
        self.avgHR = avgHR
        self.peakHR = peakHR
        self.effort1to10 = effort1to10
        self.zoneMinutes = zoneMinutes
    }
}

/// The URL hand-off to the web app's finish-session form, read by
/// `consumeWatchUrlParams` in `app/js/app.js`. Every field is an integer
/// column in `sessions`, so values are rounded the way `Math.round` would.
public enum WorkoutPrefill {
    /// Every name the web app reads, aliases included: an alias left on the base
    /// URL would take precedence over the value sent.
    static let parameterNames: Set<String> = [
        "watch", "duration", "duration_min", "calories", "cal", "avg_hr", "hr",
        "peak_hr", "max_hr", "effort", "effort_1_10", "zones", "hr_zones",
    ]

    /// The `z1:12 z2:20` text the web app's parser and progress screen read:
    /// zones 1 to 5 with at least a minute, in zone order.
    public static func zonesText(_ zoneMinutes: [Int: Int]) -> String? {
        let parts = zoneMinutes
            .filter { (1...5).contains($0.key) && $0.value > 0 }
            .sorted { $0.key < $1.key }
            .map { "z\($0.key):\($0.value)" }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// `calories` carries active calories, the figure `sessions.calories` has
    /// always held. Total calories has no URL parameter of its own, so it rides
    /// in `watch` as text that `parseAppleWatchText` reads into
    /// `total_calories` and nothing else.
    public static func queryItems(for summary: WorkoutSummary) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        func add(_ name: String, _ value: Double?) {
            guard let n = rounded(value) else { return }
            items.append(URLQueryItem(name: name, value: String(n)))
        }
        add("duration_min", summary.durationMin)
        add("calories", summary.activeCalories)
        add("avg_hr", summary.avgHR.flatMap { $0 > 0 ? $0 : nil })
        add("peak_hr", summary.peakHR.flatMap { $0 > 0 ? $0 : nil })
        if let effort = rounded(summary.effort1to10), (1...10).contains(effort) {
            items.append(URLQueryItem(name: "effort_1_10", value: String(effort)))
        }
        if let zones = zonesText(summary.zoneMinutes) {
            items.append(URLQueryItem(name: "hr_zones", value: zones))
        }
        if let total = rounded(summary.totalCalories) {
            items.append(URLQueryItem(name: "watch", value: "Total Calories \(total)"))
        }
        return items
    }

    /// The web app URL with the prefill appended. Existing query items with the
    /// same names are replaced; others and the fragment are kept.
    public static func url(base: URL, summary: WorkoutSummary) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let kept = (components.queryItems ?? []).filter { !parameterNames.contains($0.name) }
        let all = kept + queryItems(for: summary)
        components.queryItems = all.isEmpty ? nil : all
        return components.url
    }

    /// `Math.round`, for the integer columns of `sessions`. nil for a missing,
    /// negative or non-finite value.
    public static func rounded(_ value: Double?) -> Int? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return Int((value + 0.5).rounded(.down))
    }
}

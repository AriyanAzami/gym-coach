import Foundation
import GymCoachCore

/// Numbers as words in a line of text, where `MetricText` is too heavy.
enum TrainingText {
    static func number(_ value: Double?) -> String {
        value?.formatted(MetricText.format) ?? "—"
    }

    static func load(_ weight: Double?, _ unit: WeightUnit?) -> String {
        guard let weight else { return "—" }
        return unit.map { "\(number(weight)) \($0.rawValue)" } ?? number(weight)
    }

    static func setsByReps(_ sets: Int?, _ reps: Int?) -> String {
        "\(sets.map(String.init) ?? "—") × \(reps.map(String.init) ?? "—")"
    }

    static func clock(_ seconds: Int) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: .minuteSecond))
    }

    static func rest(_ seconds: Int?) -> String? {
        seconds.map { "Rest \(clock($0))" }
    }

    static func last(_ last: CoachEngine.LastLogged?, timeZone: TimeZone) -> String {
        guard let last, last.weight != nil || !(last.reps ?? []).isEmpty else { return "No history yet" }
        let reps = (last.reps ?? []).map { $0.map(String.init) ?? "–" }.joined(separator: "/")
        var text = "Last \(load(last.weight, last.unit)) × \(reps.isEmpty ? "—" : reps)"
        if let date = last.date { text += " · \(TodayPlanner.display(date, timeZone))" }
        return text
    }

    static func nextTime(_ note: NextTimeNote) -> String {
        var text = "Next time \(number(note.weight)) × \(note.reps.map(String.init) ?? "—")"
        switch note.direction {
        case .up?: text += " ↑"
        case .down?: text += " ↓"
        case nil: break
        }
        return text
    }
}

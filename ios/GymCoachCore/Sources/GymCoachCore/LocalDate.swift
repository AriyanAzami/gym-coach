import Foundation

/// A calendar date with no time and no zone, stored in Postgres `date` columns
/// as `YYYY-MM-DD`. Always built from the local calendar fields of an instant,
/// never by cutting a UTC timestamp, which shifts a day near midnight.
public struct LocalDate: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    private static let utc: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    public init?(year: Int, month: Int, day: Int) {
        let comps = DateComponents(year: year, month: month, day: day)
        guard let date = Self.utc.date(from: comps) else { return nil }
        let back = Self.utc.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    public init(_ date: Date, timeZone: TimeZone) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: date)
        self.year = c.year!
        self.month = c.month!
        self.day = c.day!
    }

    /// Uses the calendar's time zone; the fields are always Gregorian, whatever
    /// calendar the phone is set to, because Postgres dates are.
    public init(_ date: Date, calendar: Calendar) {
        self.init(date, timeZone: calendar.timeZone)
    }

    public init?(_ string: String) {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2])
        else { return nil }
        self.init(year: y, month: m, day: d)
    }

    public var description: String {
        func pad(_ n: Int, _ width: Int) -> String {
            let s = String(n)
            return String(repeating: "0", count: max(0, width - s.count)) + s
        }
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
    }

    private var utcMidnight: Date {
        Self.utc.date(from: DateComponents(year: year, month: month, day: day))!
    }

    public func adding(days: Int) -> LocalDate {
        let date = Self.utc.date(byAdding: .day, value: days, to: utcMidnight)!
        return LocalDate(date, timeZone: Self.utc.timeZone)
    }

    public func days(until other: LocalDate) -> Int {
        Self.utc.dateComponents([.day], from: utcMidnight, to: other.utcMidnight).day!
    }

    /// 1 is Monday, 7 is Sunday.
    public var isoWeekday: Int {
        let weekday = Self.utc.component(.weekday, from: utcMidnight)
        return (weekday + 5) % 7 + 1
    }

    /// Monday of the ISO week, matching `date_trunc('week', ...)` in the views.
    public var isoWeekStart: LocalDate {
        adding(days: 1 - isoWeekday)
    }

    /// The first instant of this date in the zone. Built from local noon so a
    /// zone whose midnight is skipped by a DST change still resolves.
    public func startOfDay(in timeZone: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let noon = cal.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
        return cal.startOfDay(for: noon)
    }

    public static func < (lhs: LocalDate, rhs: LocalDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = LocalDate(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a YYYY-MM-DD date")
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

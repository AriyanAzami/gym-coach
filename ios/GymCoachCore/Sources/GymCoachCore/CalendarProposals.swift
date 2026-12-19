import Foundation

public struct CalendarEvent: Hashable, Sendable {
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var calendarID: String

    public init(title: String, start: Date, end: Date, isAllDay: Bool, calendarID: String) {
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.calendarID = calendarID
    }
}

/// Owner-edited settings, stored by the app. Nothing here has a built-in
/// default: with no keywords nothing blocks training, and with no threshold no
/// busy week is proposed.
public struct ProposalSettings: Hashable, Sendable, Codable {
    public var blockingKeywords: [String]
    public var busyHoursThreshold: Double?

    public init(blockingKeywords: [String] = [], busyHoursThreshold: Double? = nil) {
        self.blockingKeywords = blockingKeywords
        self.busyHoursThreshold = busyHoursThreshold
    }
}

public struct ProposedWindow: Hashable, Sendable, Codable {
    public enum Kind: String, Hashable, Sendable, Codable {
        case noTraining
        case busy
    }

    public var kind: Kind
    public var startsOn: LocalDate
    public var endsOn: LocalDate
    /// nil means no training, as in the `availability` table. A busy proposal
    /// starts nil too and must be set by the owner before it can be saved.
    public var sessionsPerWeek: Double?
    public var maxSessionMin: Int?
    public var reason: String
    public var sourceEventTitles: [String]
    public var busyHours: Double?

    public init(
        kind: Kind,
        startsOn: LocalDate,
        endsOn: LocalDate,
        sessionsPerWeek: Double? = nil,
        maxSessionMin: Int? = nil,
        reason: String,
        sourceEventTitles: [String],
        busyHours: Double? = nil
    ) {
        self.kind = kind
        self.startsOn = startsOn
        self.endsOn = endsOn
        self.sessionsPerWeek = sessionsPerWeek
        self.maxSessionMin = maxSessionMin
        self.reason = reason
        self.sourceEventTitles = sourceEventTitles
        self.busyHours = busyHours
    }
}

public enum CalendarProposals {
    /// Proposals for the `weeksAhead` weeks starting `today`. Nothing is saved:
    /// the owner confirms or edits each window first.
    ///
    /// Events whose title contains a blocking keyword become no-training
    /// windows over their local dates. Other timed events count toward each ISO
    /// week's busy hours; all-day events that block nothing (birthdays,
    /// holidays) are not busy time.
    public static func propose(
        events: [CalendarEvent],
        calendarIDs: Set<String>,
        today: LocalDate,
        weeksAhead: Int,
        settings: ProposalSettings,
        timeZone: TimeZone
    ) -> [ProposedWindow] {
        guard weeksAhead > 0 else { return [] }
        let lastDay = today.adding(days: weeksAhead * 7 - 1)
        let horizonStart = today.startOfDay(in: timeZone)
        let horizonEnd = lastDay.adding(days: 1).startOfDay(in: timeZone)

        let keywords = settings.blockingKeywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let chosen = events
            .filter { calendarIDs.contains($0.calendarID) }
            .sorted { ($0.start, $0.end, $0.title) < ($1.start, $1.end, $1.title) }

        var blocking: [CalendarEvent] = []
        var busy: [CalendarEvent] = []
        for event in chosen {
            if keywords.contains(where: { matches(event.title, keyword: $0) }) {
                blocking.append(event)
            } else if !event.isAllDay {
                busy.append(event)
            }
        }

        let noTraining = noTrainingWindows(blocking, from: today, to: lastDay, timeZone: timeZone)
        let busyWeeks = busyWindows(
            busy,
            from: today,
            to: lastDay,
            horizon: (horizonStart, horizonEnd),
            threshold: settings.busyHoursThreshold,
            timeZone: timeZone
        )
        func rank(_ window: ProposedWindow) -> Int { window.kind == .noTraining ? 0 : 1 }
        return (noTraining + busyWeeks).sorted { ($0.startsOn, rank($0)) < ($1.startsOn, rank($1)) }
    }

    static func matches(_ title: String, keyword: String) -> Bool {
        title.range(of: keyword, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// The local dates an event occupies. An end at exactly midnight is
    /// exclusive, which covers an all-day event's end date and a timed event
    /// that runs to midnight; EventKit's 23:59:59 all-day end stays on its day.
    static func localDates(of event: CalendarEvent, timeZone: TimeZone) -> (LocalDate, LocalDate) {
        let first = LocalDate(event.start, timeZone: timeZone)
        guard event.end > event.start else { return (first, first) }
        let last = LocalDate(event.end.addingTimeInterval(-0.001), timeZone: timeZone)
        return (first, max(first, last))
    }

    /// `events` must be sorted by start, which keeps the spans sorted too.
    private static func noTrainingWindows(
        _ events: [CalendarEvent],
        from today: LocalDate,
        to lastDay: LocalDate,
        timeZone: TimeZone
    ) -> [ProposedWindow] {
        var spans: [(start: LocalDate, end: LocalDate, titles: [String])] = []
        for event in events {
            let (first, last) = localDates(of: event, timeZone: timeZone)
            let start = max(first, today)
            let end = min(last, lastDay)
            guard start <= end else { continue }
            spans.append((start, end, [event.title]))
        }

        var merged: [(start: LocalDate, end: LocalDate, titles: [String])] = []
        for span in spans {
            if let current = merged.last, span.start <= current.end.adding(days: 1) {
                merged[merged.count - 1].end = max(current.end, span.end)
                merged[merged.count - 1].titles = unique(current.titles + span.titles)
            } else {
                merged.append(span)
            }
        }

        return merged.map {
            ProposedWindow(
                kind: .noTraining,
                startsOn: $0.start,
                endsOn: $0.end,
                reason: $0.titles.joined(separator: ", "),
                sourceEventTitles: $0.titles
            )
        }
    }

    private static func busyWindows(
        _ events: [CalendarEvent],
        from today: LocalDate,
        to lastDay: LocalDate,
        horizon: (start: Date, end: Date),
        threshold: Double?,
        timeZone: TimeZone
    ) -> [ProposedWindow] {
        guard let threshold else { return [] }

        var intervals: [(start: Date, end: Date)] = []
        var titlesByWeek: [LocalDate: [String]] = [:]
        for event in events {
            let start = max(event.start, horizon.start)
            let end = min(event.end, horizon.end)
            guard start < end else { continue }
            intervals.append((start, end))
            var week = LocalDate(start, timeZone: timeZone).isoWeekStart
            let lastWeek = LocalDate(end.addingTimeInterval(-0.001), timeZone: timeZone).isoWeekStart
            while week <= lastWeek {
                titlesByWeek[week, default: []].append(event.title)
                week = week.adding(days: 7)
            }
        }
        intervals.sort { $0.start < $1.start }

        var merged: [(start: Date, end: Date)] = []
        for interval in intervals {
            if let current = merged.last, interval.start <= current.end {
                merged[merged.count - 1].end = max(current.end, interval.end)
            } else {
                merged.append(interval)
            }
        }

        var secondsByWeek: [LocalDate: TimeInterval] = [:]
        for interval in merged {
            var cursor = interval.start
            while cursor < interval.end {
                let week = LocalDate(cursor, timeZone: timeZone).isoWeekStart
                let boundary = week.adding(days: 7).startOfDay(in: timeZone)
                let segmentEnd = min(interval.end, boundary)
                secondsByWeek[week, default: 0] += segmentEnd.timeIntervalSince(cursor)
                cursor = segmentEnd
            }
        }

        return secondsByWeek.keys.sorted().compactMap { week in
            let hours = secondsByWeek[week]! / 3600
            guard hours > threshold else { return nil }
            let titles = unique(titlesByWeek[week] ?? [])
            return ProposedWindow(
                kind: .busy,
                startsOn: max(week, today),
                endsOn: min(week.adding(days: 6), lastDay),
                reason: "\(formatHours(hours)) h of calendar events this week",
                sourceEventTitles: titles,
                busyHours: hours
            )
        }
    }

    static func formatHours(_ hours: Double) -> String {
        let tenths = (hours * 10).rounded()
        return tenths.truncatingRemainder(dividingBy: 10) == 0
            ? String(Int(tenths / 10))
            : String(tenths / 10)
    }

    private static func unique(_ titles: [String]) -> [String] {
        var seen = Set<String>()
        return titles.filter { seen.insert($0).inserted }
    }
}

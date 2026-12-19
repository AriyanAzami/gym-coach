import EventKit
import GymCoachCore

enum CalendarAccess: Hashable, Sendable {
    case notDetermined
    case granted
    case denied
}

struct CalendarInfo: Hashable, Sendable, Identifiable {
    let id: String
    let title: String
    let source: String
}

protocol CalendarSource: Sendable {
    func accessStatus() -> CalendarAccess
    func requestAccess() async throws -> Bool
    func calendars() async -> [CalendarInfo]
    func events(calendarIDs: Set<String>, from start: Date, to end: Date) async -> [CalendarEvent]
}

/// The store is only used one call at a time by the calendar screen's model,
/// which is what makes the unchecked conformance safe.
final class EventKitCalendarSource: CalendarSource, @unchecked Sendable {
    private let store = EKEventStore()

    func accessStatus() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func requestAccess() async throws -> Bool {
        try await store.requestFullAccessToEvents()
    }

    func calendars() async -> [CalendarInfo] {
        store.calendars(for: .event)
            .map { CalendarInfo(id: $0.calendarIdentifier, title: $0.title, source: $0.source?.title ?? "Other") }
            .sorted { ($0.source, $0.title) < ($1.source, $1.title) }
    }

    func events(calendarIDs: Set<String>, from start: Date, to end: Date) async -> [CalendarEvent] {
        let calendars = store.calendars(for: .event).filter { calendarIDs.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty, start < end else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        return store.events(matching: predicate).map {
            CalendarEvent(
                title: $0.title ?? "",
                start: $0.startDate,
                end: $0.endDate,
                isAllDay: $0.isAllDay,
                calendarID: $0.calendar.calendarIdentifier
            )
        }
    }
}

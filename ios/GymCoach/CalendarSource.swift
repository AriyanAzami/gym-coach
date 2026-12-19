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

@MainActor
protocol CalendarSource {
    func accessStatus() -> CalendarAccess
    func requestAccess() async throws -> Bool
    func calendars() async -> [CalendarInfo]
    func events(calendarIDs: Set<String>, from start: Date, to end: Date) async -> [CalendarEvent]
}

@MainActor
final class EventKitCalendarSource: CalendarSource {
    private let store = EKEventStore()

    func accessStatus() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    /// The completion handler runs on an EventKit queue, so it is marked
    /// `@Sendable` to keep it from being inferred main-actor isolated.
    func requestAccess() async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            store.requestFullAccessToEvents { @Sendable granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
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

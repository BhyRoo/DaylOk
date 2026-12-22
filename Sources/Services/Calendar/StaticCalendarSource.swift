import Foundation
import Domain

/// A calendar source with a fixed list of events: for tests, screenshots and
/// running without calendar access. Thread-safe so tests can change it.
public final class StaticCalendarSource: CalendarEventSource, @unchecked Sendable {
    private let lock = NSLock()
    private var storedEvents: [CalendarEvent]
    private var storedAccess: CalendarAccess
    private let storedCalendars: [CalendarInfo]

    public init(events: [CalendarEvent] = [], access: CalendarAccess = .granted, calendars: [CalendarInfo]? = nil) {
        self.storedEvents = events
        self.storedAccess = access
        self.storedCalendars = calendars ?? Self.calendars(in: events)
    }

    public var events: [CalendarEvent] {
        get { lock.withLock { storedEvents } }
        set { lock.withLock { storedEvents = newValue } }
    }

    public func access() async -> CalendarAccess { lock.withLock { storedAccess } }

    public func requestAccess() async throws -> CalendarAccess {
        lock.withLock {
            if storedAccess == .notDetermined { storedAccess = .granted }
            return storedAccess
        }
    }

    public func calendars() async -> [CalendarInfo] { storedCalendars }

    public func events(from start: Date, to end: Date) async throws -> [CalendarEvent] {
        guard await access() == .granted else { return [] }
        return events.filter { $0.start < end && $0.end > start }.sorted { $0.start < $1.start }
    }

    public func changes() -> AsyncStream<Void> { AsyncStream { _ in } }

    private static func calendars(in events: [CalendarEvent]) -> [CalendarInfo] {
        var seen = Set<String>()
        return events.compactMap { event in
            guard seen.insert(event.calendarID).inserted else { return nil }
            return CalendarInfo(id: event.calendarID, title: event.calendarTitle, colorHex: event.calendarColorHex, sourceTitle: "")
        }
    }
}

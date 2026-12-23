import Foundation
import Domain

/// Calendar events next to tasks: what is on each day, where it clashes, and
/// which invitations still need an answer.
public struct CalendarService: Sendable {
    private let source: any CalendarEventSource
    private let tasks: any TaskRepository
    private let settings: any SettingsProviding
    private let timeSource: any TimeSource

    public init(
        source: any CalendarEventSource,
        tasks: any TaskRepository,
        settings: any SettingsProviding,
        timeSource: any TimeSource
    ) {
        self.source = source
        self.tasks = tasks
        self.settings = settings
        self.timeSource = timeSource
    }

    public func access() async -> CalendarAccess { await source.access() }

    public func requestAccess() async throws -> CalendarAccess { try await source.requestAccess() }

    public func calendars() async -> [CalendarInfo] { await source.calendars() }

    /// Fires when the user's calendars change, so screens can refresh.
    public func changes() -> AsyncStream<Void> { source.changes() }

    /// Whether events are shown at all: the user turned sync on and macOS
    /// granted access.
    public func isActive() async -> Bool {
        guard settings.current.calendarSyncEnabled else { return false }
        return await source.access() == .granted
    }

    /// Visible events overlapping the days `range`, or none when sync is off.
    public func events(in range: ClosedRange<EpochDay>) async throws -> [CalendarEvent] {
        let hidden = settings.current.hiddenCalendarIDs
        return try await allEvents(in: range).filter { !hidden.contains($0.calendarID) }
    }

    /// Like `events(in:)`, with hidden calendars too.
    func allEvents(in range: ClosedRange<EpochDay>) async throws -> [CalendarEvent] {
        guard await isActive() else { return [] }
        let calendar = timeSource.calendar
        return try await source.events(
            from: calendar.date(from: range.lowerBound),
            to: calendar.date(from: range.upperBound.adding(days: 1))
        )
    }

    /// Every day in `range` with its tasks, events and conflicts.
    public func agendas(in range: ClosedRange<EpochDay>) async throws -> [DayAgenda] {
        let planned = try await tasks.tasks(matching: TaskQuery(
            plannedDayRange: range.lowerBound.value...range.upperBound.value,
            sort: .planOrder,
            ascending: true
        ))
        let events = try await events(in: range)
        let builder = DayAgendaBuilder(
            calendar: timeSource.calendar,
            defaultEstimateMinutes: settings.current.defaultEstimateMinutes
        )
        let tasksByDay = Dictionary(grouping: planned) { $0.plannedDay ?? range.lowerBound }
        return stride(from: range.lowerBound.value, through: range.upperBound.value, by: 1).map { value in
            let day = EpochDay(value)
            return builder.agenda(for: day, tasks: tasksByDay[day] ?? [], events: events)
        }
    }
}

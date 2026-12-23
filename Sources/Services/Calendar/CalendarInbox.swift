import Foundation
import os
import Domain

/// Notices events that appear, move or disappear in the user's calendars and
/// keeps them for the bell until the user has dealt with them.
///
/// An actor, so two calendar changes in a row are compared one after another
/// and never report the same event twice.
public actor CalendarInbox {
    private let logger = Logger(subsystem: "com.kynora.app", category: "calendar")
    private let calendar: CalendarService
    private let store: any CalendarInboxRepository
    private let tasks: any TaskRepository
    private let reminders: ReminderScheduler
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding
    /// Titles seen while Kynora runs, to name a meeting after it is cancelled.
    /// Never written to disk.
    private var titles: [String: String] = [:]
    /// The combined notification still being collected.
    private var batch: (since: Date, fireAt: Date)?

    init(
        calendar: CalendarService,
        store: any CalendarInboxRepository,
        tasks: any TaskRepository,
        reminders: ReminderScheduler,
        timeSource: any TimeSource,
        settings: any SettingsProviding
    ) {
        self.calendar = calendar
        self.store = store
        self.tasks = tasks
        self.reminders = reminders
        self.timeSource = timeSource
        self.settings = settings
    }

    /// Compares the calendars with the last look. Run at launch and whenever
    /// macOS reports a change.
    public func sync() async {
        do {
            guard await calendar.isActive() else {
                // Connecting again later starts fresh instead of reporting
                // everything that happened in between.
                if try await !store.calendars().isEmpty { try await store.replace(events: [], calendars: []) }
                return
            }
            let now = timeSource.now
            let today = timeSource.today
            let calendars = await calendar.calendars()
            // Nothing there at all is a calendar database still loading, not
            // every meeting being cancelled.
            guard !calendars.isEmpty else { return }
            let current = try await calendar.allEvents(in: today...today.adding(days: CalendarDiffer.rememberDays))
            let seen = try await store.events(), known = try await store.calendars()
            let result = CalendarDiffer(calendar: timeSource.calendar).diff(
                seen: seen, known: known, current: current, calendars: calendars,
                hidden: settings.current.hiddenCalendarIDs, now: now
            )
            for event in current { titles[event.id] = event.title }
            guard result.events != seen.sorted(by: { $0.id < $1.id }) || result.calendars != known else { return }
            try await store.replace(events: result.events, calendars: result.calendars)
            let isNew = result.events.contains { $0.changedAt == now } || result.calendars.contains { $0.addedAt == now }
            if isNew { await announce(now: now) }
        } catch {
            logger.error("Calendar check failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// What the bell shows under "Incoming events", soonest first.
    public func items() async throws -> [IncomingEvent] {
        let waiting = try await store.events().filter { $0.change != nil }
        let newCalendars = try await store.calendars().filter { $0.addedAt != nil }
        guard !waiting.isEmpty || !newCalendars.isEmpty, await calendar.isActive() else { return [] }

        let now = timeSource.now
        let today = timeSource.today
        let hidden = settings.current.hiddenCalendarIDs
        let agendas = try await calendar.agendas(in: today...today.adding(days: CalendarDiffer.reportDays))
        let events = Dictionary(
            agendas.flatMap(\.events).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let conflicts = Set(agendas.flatMap(\.conflicts).flatMap { [$0.first.id, $0.second.id] })
        let added = Set(try await tasks.tasks(matching: TaskQuery(calendarEventIDs: Set(waiting.map(\.id))))
            .compactMap(\.calendarEventID))
        let infos = Dictionary(await calendar.calendars().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var items = waiting.compactMap { row -> IncomingEvent? in
            guard row.end > now, !hidden.contains(row.calendarID), let changedAt = row.changedAt else { return nil }
            let kind: IncomingEvent.Kind
            switch row.change {
            case .added:
                guard !added.contains(row.id) else { return nil }
                kind = .added
            case .moved: kind = .moved(from: row.previousStart)
            case .cancelled: kind = .cancelled
            case nil: return nil
            }
            var event = events[row.id]
            if event == nil {
                // Gone from the calendar: only its times are remembered.
                guard kind == .cancelled else { return nil }
                event = titles[row.id].map {
                    CalendarEvent(
                        id: row.id, calendarID: row.calendarID, calendarTitle: infos[row.calendarID]?.title ?? "",
                        title: $0, start: row.start, end: row.end
                    )
                }
            }
            return IncomingEvent(
                kind: kind, event: event, seriesID: row.seriesID, calendar: infos[row.calendarID], start: row.start,
                hasConflict: kind != .cancelled && conflicts.contains("event:\(row.id)"), changedAt: changedAt
            )
        }
        if !newCalendars.isEmpty {
            let upcoming = try await calendar.events(in: today...today.adding(days: CalendarDiffer.rememberDays))
            for known in newCalendars where !hidden.contains(known.id) {
                guard let info = infos[known.id], let addedAt = known.addedAt else { continue }
                items.append(IncomingEvent(
                    kind: .newCalendar(eventCount: upcoming.count { $0.calendarID == known.id }),
                    seriesID: "calendar-\(known.id)", calendar: info, start: addedAt, changedAt: addedAt
                ))
            }
        }
        return items.sorted { $0.start < $1.start }
    }

    /// Takes one line off the list. The event itself stays in Upcoming.
    public func dismiss(_ item: IncomingEvent) async throws {
        try await dismiss { event in event.seriesID == item.seriesID } calendars: { "calendar-\($0.id)" == item.seriesID }
    }

    public func dismissAll() async throws {
        try await dismiss { _ in true } calendars: { _ in true }
    }

    private func dismiss(events matches: (SeenEvent) -> Bool, calendars matchesCalendar: (KnownCalendar) -> Bool) async throws {
        let events = try await store.events().compactMap { row -> SeenEvent? in
            guard row.change != nil, matches(row) else { return row }
            // A cancelled meeting is gone; the rest is simply known from now on.
            guard row.change != .cancelled else { return nil }
            var known = row
            known.change = nil
            known.previousStart = nil
            known.changedAt = nil
            return known
        }
        let calendars = try await store.calendars().map { matchesCalendar($0) ? KnownCalendar(id: $0.id) : $0 }
        try await store.replace(events: events, calendars: calendars)
        if try await items().isEmpty { await listOpened() }
    }

    /// The user is looking at the list: no need to announce it any more.
    public func listOpened() async {
        batch = nil
        await reminders.cancelIncoming()
    }

    /// Changes close together become one notification, sent once the first
    /// of them has waited for the configured time.
    private func announce(now: Date) async {
        guard settings.current.incomingEventsNotify else { return }
        let current: (since: Date, fireAt: Date)
        if let batch, batch.fireAt > now {
            current = batch
        } else {
            current = (now, now.addingTimeInterval(TimeInterval(max(0, settings.current.incomingMergeMinutes) * 60)))
        }
        batch = current
        guard let items = try? await items().filter({ $0.changedAt >= current.since }), !items.isEmpty else { return }
        let today = timeSource.today
        await reminders.announceIncoming(
            Self.summary(items, conflictsToday: items.count { $0.hasConflict && timeSource.epochDay($0.start) == today }),
            at: current.fireAt, isImmediate: current.fireAt <= now
        )
    }

    /// "3 new events · 1 moved · 1 conflict today"
    static func summary(_ items: [IncomingEvent], conflictsToday: Int) -> String {
        var added = 0, moved = 0, cancelled = 0, calendars: [String] = []
        for item in items {
            switch item.kind {
            case .added: added += 1
            case .moved: moved += 1
            case .cancelled: cancelled += 1
            case .newCalendar: calendars.append("New calendar: \(item.calendar?.title ?? "")")
            }
        }
        var parts: [String] = []
        if added > 0 { parts.append(added == 1 ? "1 new event" : "\(added) new events") }
        if moved > 0 { parts.append("\(moved) moved") }
        if cancelled > 0 { parts.append("\(cancelled) cancelled") }
        parts += calendars
        if conflictsToday > 0 { parts.append(conflictsToday == 1 ? "1 conflict today" : "\(conflictsToday) conflicts today") }
        return parts.joined(separator: " · ")
    }
}

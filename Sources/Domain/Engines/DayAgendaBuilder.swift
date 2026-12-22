import Foundation

/// Something on the calendar for a day: a task or a calendar event.
public enum AgendaItem: Identifiable, Hashable, Sendable {
    case task(WorkTask)
    case event(CalendarEvent)

    public var id: String {
        switch self {
        case let .task(task): "task:\(task.id.rawValue)"
        case let .event(event): "event:\(event.id)"
        }
    }

    public var title: String {
        switch self {
        case let .task(task): task.title
        case let .event(event): event.title
        }
    }
}

/// An item with a time slot on the day, in minutes from midnight.
public struct AgendaEntry: Identifiable, Hashable, Sendable {
    public var item: AgendaItem
    public var startMinutes: Int
    public var endMinutes: Int
    /// Overlaps another item that takes time on this day.
    public var hasConflict: Bool
    /// For an event that has already been added as a task: that task.
    public var linkedTaskID: TaskID?

    public var id: String { item.id }
}

/// Two items whose time overlaps.
public struct AgendaConflict: Identifiable, Hashable, Sendable {
    public var first: AgendaItem
    public var second: AgendaItem
    public var overlapMinutes: Int

    public var id: String { "\(first.id)|\(second.id)" }
}

/// One day of tasks and calendar events, with the clashes between them.
public struct DayAgenda: Identifiable, Hashable, Sendable {
    public var day: EpochDay
    /// Timed tasks and events, in start order.
    public var entries: [AgendaEntry]
    public var allDayEvents: [CalendarEvent]
    /// Tasks planned for the day without a start time.
    public var unscheduledTasks: [WorkTask]
    public var conflicts: [AgendaConflict]

    public var id: EpochDay { day }

    public var tasks: [WorkTask] {
        entries.compactMap { if case let .task(task) = $0.item { task } else { nil } } + unscheduledTasks
    }

    public var events: [CalendarEvent] {
        allDayEvents + entries.compactMap { if case let .event(event) = $0.item { event } else { nil } }
    }

    public var isEmpty: Bool { entries.isEmpty && allDayEvents.isEmpty && unscheduledTasks.isEmpty }

    /// Invitations on this day still waiting for an answer.
    public var pendingInvitations: [CalendarEvent] { events.filter(\.needsResponse) }
}

/// Puts a day's tasks and calendar events on one timeline and finds where
/// they collide — a meeting on top of planned work, two meetings at once, or
/// two tasks scheduled over each other.
///
/// Only things that really take time can conflict: open tasks with a start
/// time, and timed events the user has not declined. A task created from an
/// event stands in for that event, so the pair is never reported against
/// itself.
public struct DayAgendaBuilder: Sendable {
    private let calendar: Calendar
    private let defaultEstimateMinutes: Int

    public init(calendar: Calendar, defaultEstimateMinutes: Int) {
        self.calendar = calendar
        self.defaultEstimateMinutes = defaultEstimateMinutes
    }

    /// - Parameters:
    ///   - tasks: Tasks planned for `day` (any status).
    ///   - events: Events overlapping `day`; others are ignored.
    public func agenda(for day: EpochDay, tasks: [WorkTask], events: [CalendarEvent]) -> DayAgenda {
        let dayStart = calendar.date(from: day)
        let nextDayStart = calendar.date(from: day.adding(days: 1))
        let dayEvents = events.filter { $0.start < nextDayStart && $0.end > dayStart }
        let dayTasks = tasks.filter { $0.plannedDay == day && $0.status != .cancelled }

        let linkedTasks = Dictionary(
            dayTasks.compactMap { task in task.calendarEventID.map { ($0, task) } },
            uniquingKeysWith: { first, _ in first }
        )

        var entries: [AgendaEntry] = []
        var unscheduled: [WorkTask] = []
        for task in dayTasks {
            guard let start = task.scheduledStartMinutes else {
                unscheduled.append(task)
                continue
            }
            let end = min(24 * 60, start + max(1, task.plannedMinutes(default: defaultEstimateMinutes)))
            entries.append(AgendaEntry(item: .task(task), startMinutes: start, endMinutes: end, hasConflict: false))
        }
        for event in dayEvents where !event.isAllDay {
            let start = event.start <= dayStart ? 0 : calendar.minutesFromMidnight(event.start)
            let end = event.end >= nextDayStart ? 24 * 60 : calendar.minutesFromMidnight(event.end)
            entries.append(AgendaEntry(
                item: .event(event),
                startMinutes: start,
                endMinutes: max(end, start),
                hasConflict: false,
                linkedTaskID: linkedTasks[event.id]?.id
            ))
        }

        let conflicts = findConflicts(entries, linkedTasks: linkedTasks)
        let conflicted = Set(conflicts.flatMap { [$0.first.id, $0.second.id] })
        for index in entries.indices where conflicted.contains(entries[index].id) {
            entries[index].hasConflict = true
        }
        entries.sort { lhs, rhs in
            lhs.startMinutes != rhs.startMinutes ? lhs.startMinutes < rhs.startMinutes : lhs.endMinutes > rhs.endMinutes
        }

        return DayAgenda(
            day: day,
            entries: entries,
            allDayEvents: dayEvents.filter(\.isAllDay).sorted { $0.title < $1.title },
            unscheduledTasks: unscheduled.sorted { $0.priority > $1.priority },
            conflicts: conflicts
        )
    }

    private func findConflicts(_ entries: [AgendaEntry], linkedTasks: [String: WorkTask]) -> [AgendaConflict] {
        // Events that already have a timed task standing in for them.
        let representedEvents = Set(linkedTasks.compactMap { eventID, task in
            task.scheduledStartMinutes != nil && task.status.isOpen ? eventID : nil
        })
        let candidates = entries
            .filter { entry in
                switch entry.item {
                case let .task(task): task.status.isOpen
                case let .event(event): event.blocksTime && !representedEvents.contains(event.id)
                }
            }
            .sorted { $0.startMinutes < $1.startMinutes }

        var conflicts: [AgendaConflict] = []
        for (index, first) in candidates.enumerated() {
            for second in candidates[(index + 1)...] {
                guard second.startMinutes < first.endMinutes else { break }
                let overlap = min(first.endMinutes, second.endMinutes) - second.startMinutes
                guard overlap > 0 else { continue }
                conflicts.append(AgendaConflict(first: first.item, second: second.item, overlapMinutes: overlap))
            }
        }
        return conflicts
    }
}

/// Free time between the things already on a day — what the planner offers
/// when the user picks a start time for a task.
public enum ScheduleGapFinder {
    /// Gaps of at least `minimumLength` minutes inside `window`, around the
    /// `busy` intervals (minutes from midnight; overlapping is fine).
    public static func gaps(
        busy: [(start: Int, end: Int)],
        within window: Range<Int>,
        minimumLength: Int = 15
    ) -> [Range<Int>] {
        guard !window.isEmpty else { return [] }
        let sorted = busy
            .map { (max($0.start, window.lowerBound), min($0.end, window.upperBound)) }
            .filter { $0.0 < $0.1 }
            .sorted { $0.0 < $1.0 }
        var gaps: [Range<Int>] = []
        var cursor = window.lowerBound
        for (start, end) in sorted {
            if start - cursor >= minimumLength { gaps.append(cursor..<start) }
            cursor = max(cursor, end)
        }
        if window.upperBound - cursor >= minimumLength { gaps.append(cursor..<window.upperBound) }
        return gaps
    }

    /// The earliest start at or after `notBefore` where `duration` minutes fit.
    public static func firstFit(
        duration: Int,
        busy: [(start: Int, end: Int)],
        within window: Range<Int>,
        notBefore: Int
    ) -> Int? {
        let lower = max(window.lowerBound, notBefore)
        guard lower < window.upperBound else { return nil }
        return gaps(busy: busy, within: lower..<window.upperBound, minimumLength: max(1, duration))
            .first?.lowerBound
    }
}

extension DayAgenda {
    /// Time already taken on this day — open timed tasks and events that
    /// block time — optionally leaving one task out (the one being placed).
    public func busyIntervals(excluding taskID: TaskID? = nil) -> [(start: Int, end: Int)] {
        entries.compactMap { entry in
            switch entry.item {
            case let .task(task):
                guard task.status.isOpen, task.id != taskID else { return nil }
            case let .event(event):
                // An event already added as a task is represented by that task.
                guard event.blocksTime, entry.linkedTaskID == nil else { return nil }
            }
            return (entry.startMinutes, entry.endMinutes)
        }
    }
}

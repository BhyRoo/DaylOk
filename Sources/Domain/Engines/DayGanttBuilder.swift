import Foundation

/// One row of the day's Gantt chart: a task (or a meeting) with its planned
/// slot and the work actually done on it.
///
/// Plan and actual are kept apart on purpose. The plan is the slot the user
/// chose; the actual is built only from real work sessions — Start, Pause,
/// Resume, Complete — so the chart can never be "corrected" by dragging, and
/// a finished task shows honestly whether it took less or more than planned.
public struct GanttRow: Identifiable, Hashable, Sendable {
    public enum Subject: Hashable, Sendable {
        case task(WorkTask)
        case event(CalendarEvent)
    }

    /// One stretch of real work, in minutes from midnight on the charted day.
    public struct Segment: Hashable, Sendable {
        public var start: Int
        public var end: Int
        /// Still being worked on right now.
        public var isRunning: Bool
    }

    public var subject: Subject
    /// The planned slot, if the task has a start time (or the meeting's time).
    public var planned: Range<Int>?
    /// Work done on the charted day.
    public var actual: [Segment]
    /// Planned length in minutes (the estimate, or the meeting's length).
    public var plannedMinutes: Int
    /// All work ever logged on the task, in minutes (not only today's).
    public var actualMinutes: Int
    /// The planned slot overlaps another open task or a meeting.
    public var hasConflict: Bool

    public var id: String {
        switch subject {
        case let .task(task): "task:\(task.id.rawValue)"
        case let .event(event): "event:\(event.id)"
        }
    }

    public var task: WorkTask? { if case let .task(task) = subject { task } else { nil } }

    public var isCompleted: Bool { task?.status == .completed }

    /// Work done against the plan: 1.0 when finished, otherwise actual over
    /// planned time (can pass 1.0 when a task runs over).
    public var progress: Double {
        if isCompleted { return 1 }
        guard plannedMinutes > 0 else { return 0 }
        return Double(actualMinutes) / Double(plannedMinutes)
    }

    /// For a completed task: actual minus planned minutes. Negative means it
    /// was finished faster than planned.
    public var varianceMinutes: Int? {
        guard isCompleted, actualMinutes > 0 else { return nil }
        return actualMinutes - plannedMinutes
    }

    /// Earliest and latest minute this row draws anything at.
    public var extent: Range<Int>? {
        let starts = [planned?.lowerBound].compactMap { $0 } + actual.map(\.start)
        let ends = [planned?.upperBound].compactMap { $0 } + actual.map(\.end)
        guard let lower = starts.min(), let upper = ends.max() else { return nil }
        return lower..<max(upper, lower + 1)
    }
}

/// Builds the day's Gantt rows: one row per task on the plan (and per
/// meeting), each with its planned bar and its actual work segments.
public struct DayGanttBuilder: Sendable {
    private let calendar: Calendar
    private let defaultEstimateMinutes: Int

    public init(calendar: Calendar, defaultEstimateMinutes: Int) {
        self.calendar = calendar
        self.defaultEstimateMinutes = defaultEstimateMinutes
    }

    /// - Parameters:
    ///   - tasks: Tasks planned for `day`, in plan order.
    ///   - sessions: Every work session of those tasks, keyed by task.
    ///   - events: Meetings for the day with their minutes (already clipped).
    public func rows(
        day: EpochDay,
        tasks: [WorkTask],
        sessions: [TaskID: [WorkSession]],
        events: [(event: CalendarEvent, start: Int, end: Int)] = [],
        now: Date
    ) -> [GanttRow] {
        let dayStart = calendar.date(from: day)
        let nextDayStart = calendar.date(from: day.adding(days: 1))

        func minutes(_ date: Date) -> Int {
            if date <= dayStart { return 0 }
            if date >= nextDayStart { return 24 * 60 }
            return calendar.minutesFromMidnight(date)
        }

        var rows: [GanttRow] = tasks.filter { $0.status != .cancelled }.map { task in
            let planned = task.scheduledStartMinutes.map { start in
                start..<min(24 * 60, start + max(1, task.plannedMinutes(default: defaultEstimateMinutes)))
            }
            let taskSessions = sessions[task.id] ?? []
            let segments: [GanttRow.Segment] = taskSessions
                .filter { session in
                    let end = session.endedAt ?? now
                    return session.startedAt < nextDayStart && end > dayStart
                }
                .sorted { $0.startedAt < $1.startedAt }
                .map { session in
                    let start = minutes(session.startedAt)
                    let end = minutes(session.endedAt ?? now)
                    return GanttRow.Segment(start: start, end: max(end, start), isRunning: session.isRunning)
                }
            let worked = taskSessions.reduce(0) { $0 + $1.seconds(now: now) } / 60
            return GanttRow(
                subject: .task(task),
                planned: planned,
                actual: segments,
                plannedMinutes: task.plannedMinutes(default: defaultEstimateMinutes),
                actualMinutes: worked,
                hasConflict: false
            )
        }
        rows += events.map { item in
            GanttRow(
                subject: .event(item.event),
                planned: item.start..<max(item.end, item.start + 1),
                actual: [],
                plannedMinutes: max(0, item.end - item.start),
                actualMinutes: 0,
                hasConflict: false
            )
        }

        // A plan that overlaps another open task or a meeting is flagged.
        let blocking = rows.compactMap { row -> (id: String, start: Int, end: Int)? in
            guard let planned = row.planned else { return nil }
            switch row.subject {
            case let .task(task): guard task.status.isOpen else { return nil }
            case let .event(event): guard event.blocksTime else { return nil }
            }
            return (row.id, planned.lowerBound, planned.upperBound)
        }
        let conflicted = Set(ScheduleLanePacker.pack(blocking).filter(\.hasConflict).map(\.id))
        for index in rows.indices where conflicted.contains(rows[index].id) {
            rows[index].hasConflict = true
        }

        // Timed rows in start order; rows with no plan (worked on without a
        // set time, or not started) follow in plan order.
        return rows.enumerated()
            .sorted { lhs, rhs in
                let left = lhs.element.planned?.lowerBound ?? lhs.element.actual.first?.start
                let right = rhs.element.planned?.lowerBound ?? rhs.element.actual.first?.start
                switch (left, right) {
                case let (l?, r?): return l != r ? l < r : lhs.offset < rhs.offset
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }
}

/// Story points done per working day — the user's velocity — and how
/// today's plan compares to it.
public struct Velocity: Hashable, Sendable {
    /// Average points completed per working day over the window (excluding today).
    public var pointsPerDay: Double
    /// Working days the average is taken over.
    public var days: Int
    /// Points on today's plan (open and finished).
    public var plannedToday: Int
    /// Points finished today.
    public var completedToday: Int

    public init(pointsPerDay: Double, days: Int, plannedToday: Int, completedToday: Int) {
        self.pointsPerDay = pointsPerDay
        self.days = days
        self.plannedToday = plannedToday
        self.completedToday = completedToday
    }

    /// Share of today's planned points already done.
    public var todayProgress: Double {
        plannedToday > 0 ? Double(completedToday) / Double(plannedToday) : 0
    }
}

public enum VelocityCalculator {
    /// - Parameters:
    ///   - completed: Completed tasks, any day (others are ignored).
    ///   - planned: Tasks planned for `day`.
    ///   - window: How many past working days the average covers.
    public static func velocity(
        day: EpochDay,
        completed: [WorkTask],
        planned: [WorkTask],
        settings: AppSettings,
        calendar: Calendar,
        window: Int = 10
    ) -> Velocity {
        var workingDays: [EpochDay] = []
        var cursor = day.adding(days: -1)
        // Look back far enough to find `window` working days.
        while workingDays.count < window, cursor > day.adding(days: -window * 3) {
            if settings.isWorkingDay(cursor, calendar: calendar) { workingDays.append(cursor) }
            cursor = cursor.adding(days: -1)
        }
        let windowDays = Set(workingDays)
        var total = 0
        var doneToday = 0
        for task in completed where task.status == .completed {
            guard let points = task.points, let completedAt = task.completedAt else { continue }
            let completedDay = calendar.epochDay(for: completedAt)
            if windowDays.contains(completedDay) { total += points }
            if completedDay == day { doneToday += points }
        }
        let plannedPoints = planned.filter { $0.status != .cancelled }.compactMap(\.points).reduce(0, +)
        return Velocity(
            pointsPerDay: workingDays.isEmpty ? 0 : Double(total) / Double(workingDays.count),
            days: workingDays.count,
            plannedToday: plannedPoints,
            completedToday: doneToday
        )
    }
}

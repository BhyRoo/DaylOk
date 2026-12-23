import Foundation
import Domain

/// The period a report covers.
public enum ReportRange: Hashable, Sendable {
    case day(EpochDay)
    case week(containing: EpochDay)
    case month(containing: EpochDay)
    case custom(ClosedRange<Int>)
    case all

    public func resolve(calendar: Calendar, earliest: EpochDay, latest: EpochDay) -> ClosedRange<Int> {
        switch self {
        case let .day(day):
            return day.value...day.value
        case let .week(day):
            let date = calendar.date(from: day)
            guard let interval = calendar.dateInterval(of: .weekOfYear, for: date) else {
                return day.value...day.value
            }
            let start = calendar.epochDay(for: interval.start)
            return start.value...start.adding(days: 6).value
        case let .month(day):
            let date = calendar.date(from: day)
            guard let interval = calendar.dateInterval(of: .month, for: date) else {
                return day.value...day.value
            }
            let start = calendar.epochDay(for: interval.start)
            let end = calendar.epochDay(for: interval.end.addingTimeInterval(-1))
            return start.value...end.value
        case let .custom(range):
            return range
        case .all:
            return min(earliest.value, latest.value)...max(earliest.value, latest.value)
        }
    }

    public var title: String {
        switch self {
        case .day: "Daily report"
        case .week: "Weekly report"
        case .month: "Monthly report"
        case .custom: "Custom range report"
        case .all: "Full work history"
        }
    }
}

/// Everything the workbook builder needs, gathered once.
///
/// The builder is pure: given this value it produces the same bytes every
/// time, which is what makes the export testable.
public struct ReportData: Sendable {
    public let range: ClosedRange<Int>
    public let rangeTitle: String
    public let generatedAt: Date
    public let calendar: Calendar
    public let settings: AppSettings
    public let tasks: [WorkTask]
    public let sessionsByTask: [TaskID: [WorkSession]]
    public let events: [TaskEvent]
    public let notes: [Note]
    public let categories: [CategoryID: TaskCategory]
    public let plans: [EpochDay: DailyPlan]
    public let statistics: RangeStatistics
    public let captures: [ReportCapture]

    public init(
        range: ClosedRange<Int>,
        rangeTitle: String,
        generatedAt: Date,
        calendar: Calendar,
        settings: AppSettings,
        tasks: [WorkTask],
        sessionsByTask: [TaskID: [WorkSession]],
        events: [TaskEvent],
        notes: [Note],
        categories: [CategoryID: TaskCategory],
        plans: [EpochDay: DailyPlan],
        statistics: RangeStatistics,
        captures: [ReportCapture] = []
    ) {
        self.range = range
        self.rangeTitle = rangeTitle
        self.generatedAt = generatedAt
        self.calendar = calendar
        self.settings = settings
        self.tasks = tasks
        self.sessionsByTask = sessionsByTask
        self.events = events
        self.notes = notes
        self.categories = categories
        self.plans = plans
        self.statistics = statistics
        self.captures = captures
    }

    public func actualMinutes(for task: WorkTask) -> Int {
        (sessionsByTask[task.id] ?? []).reduce(0) { $0 + $1.seconds(now: generatedAt) / 60 }
    }

    /// Days on which real work happened for a task — used to draw the actual bar.
    public func workedDays(for task: WorkTask) -> Set<EpochDay> {
        var days: Set<EpochDay> = []
        for session in sessionsByTask[task.id] ?? [] {
            days.formUnion(session.minutesPerDay(now: generatedAt, calendar: calendar).keys)
        }
        return days
    }

    public func categoryName(for task: WorkTask) -> String {
        task.displayCategoryName(in: categories)
    }

    /// Planned span of a task, clamped to the reporting range.
    public func plannedSpan(for task: WorkTask) -> ClosedRange<Int>? {
        let start = task.plannedDay ?? task.dueAt.map { calendar.epochDay(for: $0) }
        guard let start else { return nil }
        let end = task.dueAt.map { calendar.epochDay(for: $0) } ?? start
        let lower = min(start.value, end.value)
        let upper = max(start.value, end.value)
        return lower...upper
    }
}

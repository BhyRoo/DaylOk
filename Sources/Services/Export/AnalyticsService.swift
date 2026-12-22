import Foundation
import Domain

/// Headline numbers for the dashboard.
public struct DashboardSummary: Sendable {
    public let today: EpochDay
    public let plannedToday: [WorkTask]
    public let completedToday: Int
    public let remainingToday: Int
    public let overdue: [WorkTask]
    public let delayed: [WorkTask]
    public let criticalAndHigh: [WorkTask]
    public let backlogCount: Int
    public let workload: Workload
    public let warnings: [PlanWarning]
    public let weekStatistics: RangeStatistics
    public let monthStatistics: RangeStatistics
    public let running: (task: WorkTask, session: WorkSession)?
    public let planConfirmed: Bool
    public let reviewDone: Bool
}

/// Produces the statistics shown on the dashboard and the reports screen.
public struct AnalyticsService: Sendable {
    private let tasks: any TaskRepository
    private let sessions: any WorkSessionRepository
    private let plans: any DailyPlanRepository
    private let categories: any CategoryRepository
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding

    public init(
        tasks: any TaskRepository,
        sessions: any WorkSessionRepository,
        plans: any DailyPlanRepository,
        categories: any CategoryRepository,
        timeSource: any TimeSource,
        settings: any SettingsProviding
    ) {
        self.tasks = tasks
        self.sessions = sessions
        self.plans = plans
        self.categories = categories
        self.timeSource = timeSource
        self.settings = settings
    }

    private var calendar: Calendar { timeSource.calendar }

    public func statistics(range: ClosedRange<Int>) async throws -> RangeStatistics {
        let analyzer = ProductivityAnalyzer(calendar: calendar, settings: settings.current)
        let all = try await tasks.tasks(matching: TaskQuery(sort: .createdAt, ascending: true))
        let relevant = all.filter { range.contains(analyzer.reportingDay(for: $0).value) }
        let start = calendar.date(from: EpochDay(range.lowerBound))
        let end = calendar.date(from: EpochDay(range.upperBound).adding(days: 1))
        return analyzer.statistics(
            range: range,
            tasks: relevant,
            sessions: try await sessions.sessions(in: start...end),
            categories: try await categories.all(includeArchived: true),
            now: timeSource.now
        )
    }

    public func weekRange(containing day: EpochDay) -> ClosedRange<Int> {
        let date = calendar.date(from: day)
        guard let interval = calendar.dateInterval(of: .weekOfYear, for: date) else {
            return day.value...day.value
        }
        let start = calendar.epochDay(for: interval.start)
        return start.value...start.adding(days: 6).value
    }

    public func monthRange(containing day: EpochDay) -> ClosedRange<Int> {
        let date = calendar.date(from: day)
        guard let interval = calendar.dateInterval(of: .month, for: date) else {
            return day.value...day.value
        }
        let start = calendar.epochDay(for: interval.start)
        let end = calendar.epochDay(for: interval.end.addingTimeInterval(-1))
        return start.value...end.value
    }

    public func dashboard() async throws -> DashboardSummary {
        let today = timeSource.today
        let now = timeSource.now
        let current = settings.current
        let scheduler = TaskScheduler(timeSource: timeSource, settings: current)
        let planner = WorkloadPlanner(settings: current, calendar: calendar)

        let plannedToday = scheduler.activeOrder(try await tasks.tasks(matching: .planned(on: today)))
        let open = try await tasks.tasks(matching: .open())
        let plan = try await plans.plan(day: today)
        let range = calendar.date(from: today)...calendar.date(from: today.adding(days: 1))
        let todaySessions = try await sessions.sessions(in: range)

        let workload = planner.workload(
            day: today,
            tasks: plannedToday,
            sessions: todaySessions,
            capacityOverride: plan?.capacityMinutes,
            now: now
        )

        var running: (task: WorkTask, session: WorkSession)?
        if let session = try await sessions.runningSession(),
           let task = try await tasks.task(id: session.taskID) {
            running = (task, session)
        }

        return DashboardSummary(
            today: today,
            plannedToday: plannedToday,
            completedToday: plannedToday.count(where: { $0.status == .completed }),
            remainingToday: plannedToday.count(where: { $0.status.isOpen }),
            overdue: scheduler.activeOrder(open.filter { $0.isOverdue(at: now, calendar: calendar) }),
            delayed: scheduler.activeOrder(
                open.filter {
                    !$0.isOverdue(at: now, calendar: calendar) && $0.isCarryOverCandidate(at: now, calendar: calendar)
                }
            ),
            criticalAndHigh: scheduler.activeOrder(open.filter { $0.priority >= .high }),
            backlogCount: try await tasks.count(matching: .backlog()),
            workload: workload,
            warnings: planner.warnings(day: today, tasks: plannedToday, workload: workload, now: now),
            weekStatistics: try await statistics(range: weekRange(containing: today)),
            monthStatistics: try await statistics(range: monthRange(containing: today)),
            running: running,
            planConfirmed: plan?.isConfirmed ?? false,
            reviewDone: plan?.reviewedAt != nil
        )
    }
}

import Foundation

public struct DailyReview: Sendable {
    public let day: EpochDay
    public let completed: [WorkTask]
    public let incomplete: [WorkTask]
    public let delayed: [WorkTask]
    public let cancelled: [WorkTask]
    public let workload: Workload
    public let actualMinutesByTask: [TaskID: Int]
    public let notes: [Note]
    public let plan: DailyPlan?

    public init(
        day: EpochDay,
        completed: [WorkTask],
        incomplete: [WorkTask],
        delayed: [WorkTask],
        cancelled: [WorkTask],
        workload: Workload,
        actualMinutesByTask: [TaskID: Int],
        notes: [Note],
        plan: DailyPlan?
    ) {
        self.day = day
        self.completed = completed
        self.incomplete = incomplete
        self.delayed = delayed
        self.cancelled = cancelled
        self.workload = workload
        self.actualMinutesByTask = actualMinutesByTask
        self.notes = notes
        self.plan = plan
    }

    public var completionRate: Double {
        let total = completed.count + incomplete.count
        return total > 0 ? Double(completed.count) / Double(total) : 0
    }

    /// Open high/critical work that the user must explicitly resolve before the
    /// day is closed out.
    public var requiresAttention: [WorkTask] {
        incomplete.filter { $0.priority.requiresExplicitResolution }
    }
}

public struct DailyReviewBuilder: Sendable {
    private let settings: AppSettings
    private let calendar: Calendar

    public init(settings: AppSettings, calendar: Calendar) {
        self.settings = settings
        self.calendar = calendar
    }

    public func build(
        day: EpochDay,
        tasks: [WorkTask],
        sessions: [WorkSession],
        notes: [Note],
        plan: DailyPlan?,
        now: Date
    ) -> DailyReview {
        let planner = WorkloadPlanner(settings: settings, calendar: calendar)
        let analyzer = ProductivityAnalyzer(calendar: calendar, settings: settings)
        let workload = planner.workload(
            day: day,
            tasks: tasks,
            sessions: sessions,
            capacityOverride: plan?.capacityMinutes,
            now: now
        )
        let completed = tasks.filter { $0.status == .completed }
        let cancelled = tasks.filter { $0.status == .cancelled }
        let incomplete = tasks.filter(\.status.isOpen)
        let delayed = incomplete.filter {
            $0.isOverdue(at: now, calendar: calendar) || $0.carriedOverCount > 0
        }

        return DailyReview(
            day: day,
            completed: completed.sorted { ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast) },
            incomplete: TaskScheduler(
                timeSource: FixedTimeSource(now: now, calendar: calendar),
                settings: settings
            ).activeOrder(incomplete),
            delayed: delayed,
            cancelled: cancelled,
            workload: workload,
            actualMinutesByTask: analyzer.actualMinutesByTask(sessions: sessions, now: now),
            notes: notes.sorted { $0.createdAt < $1.createdAt },
            plan: plan
        )
    }
}

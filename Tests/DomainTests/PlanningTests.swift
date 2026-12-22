import Foundation
import Testing
@testable import Domain

@Suite("Planning and priority")
struct PlanningTests {
    private let calendar = Fixture.calendar()

    @Test("Workload adds up planned minutes and flags an overloaded day")
    func overload() {
        let settings = AppSettings.default // 09:00–17:00 → 480 minutes
        let planner = WorkloadPlanner(settings: settings, calendar: calendar)
        let day = Fixture.day("2026-03-02", calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar)
        let tasks = [
            Fixture.task("A", day: day, estimate: 240),
            Fixture.task("B", day: day, estimate: 240),
            Fixture.task("C", priority: .low, day: day, estimate: 120),
        ]

        let workload = planner.workload(day: day, tasks: tasks, sessions: [], now: now)
        #expect(workload.plannedMinutes == 600)
        #expect(workload.isOverloaded)
        #expect(workload.overloadMinutes == 120)

        let warnings = planner.warnings(day: day, tasks: tasks, workload: workload, now: now)
        let overload = warnings.first { $0.kind == .overloaded }
        #expect(overload?.severity == .caution)
        // The flexible task is offered as the one to move.
        #expect(overload?.taskIDs == [tasks[2].id])
    }

    @Test("Too many critical tasks raises a critical warning")
    func tooManyCritical() {
        var settings = AppSettings.default
        settings.maxCriticalTasksPerDay = 2
        let planner = WorkloadPlanner(settings: settings, calendar: calendar)
        let day = Fixture.day("2026-03-02", calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar)
        let tasks = (1...3).map { Fixture.task("Critical \($0)", priority: .critical, day: day, estimate: 30) }

        let workload = planner.workload(day: day, tasks: tasks, sessions: [], now: now)
        let warnings = planner.warnings(day: day, tasks: tasks, workload: workload, now: now)
        #expect(warnings.contains { $0.kind == .tooManyCritical && $0.severity == .critical })
    }

    @Test("Overlapping scheduled slots are reported as conflicts")
    func conflicts() {
        let planner = WorkloadPlanner(settings: .default, calendar: calendar)
        let day = Fixture.day("2026-03-02", calendar: calendar)
        let now = Fixture.date("2026-03-02 08:00", calendar: calendar)
        let tasks = [
            Fixture.task("Standup", day: day, start: 9 * 60, estimate: 60),
            Fixture.task("Incident review", day: day, start: 9 * 60 + 30, estimate: 60),
        ]
        let workload = planner.workload(day: day, tasks: tasks, sessions: [], now: now)
        let warnings = planner.warnings(day: day, tasks: tasks, workload: workload, now: now)
        let conflict = warnings.first { $0.kind == .scheduleConflict }
        #expect(conflict != nil)
        #expect(conflict?.taskIDs.count == 2)
    }

    @Test("A deadline that cannot fit in the remaining time is at risk")
    func deadlineRisk() {
        let planner = WorkloadPlanner(settings: .default, calendar: calendar)
        let day = Fixture.day("2026-03-02", calendar: calendar)
        let now = Fixture.date("2026-03-02 16:00", calendar: calendar)
        let tasks = [
            Fixture.task(
                "Quarterly report",
                priority: .high,
                day: day,
                due: Fixture.date("2026-03-02 17:00", calendar: calendar),
                estimate: 180
            ),
        ]
        let workload = planner.workload(day: day, tasks: tasks, sessions: [], now: now)
        let warnings = planner.warnings(day: day, tasks: tasks, workload: workload, now: now)
        #expect(warnings.contains { $0.kind == .deadlineAtRisk && $0.severity == .critical })
    }

    @Test("Actual minutes are attributed to each day a session covers")
    func sessionsAcrossMidnight() {
        let planner = WorkloadPlanner(settings: .default, calendar: calendar)
        let day = Fixture.day("2026-03-02", calendar: calendar)
        let now = Fixture.date("2026-03-03 10:00", calendar: calendar)
        let session = WorkSession(
            taskID: TaskID(),
            startedAt: Fixture.date("2026-03-02 23:30", calendar: calendar),
            endedAt: Fixture.date("2026-03-03 00:30", calendar: calendar)
        )
        let split = session.minutesPerDay(now: now, calendar: calendar)
        #expect(split[day] == 30)
        #expect(split[day.adding(days: 1)] == 30)

        let workload = planner.workload(day: day, tasks: [], sessions: [session], now: now)
        #expect(workload.actualMinutes == 30)
    }

    @Test("The active list puts overdue, in-progress and critical work first")
    func ordering() {
        let now = Fixture.date("2026-03-02 10:00", calendar: calendar)
        let timeSource = FixedTimeSource(now: now, calendar: calendar)
        let scheduler = TaskScheduler(timeSource: timeSource, settings: .default)
        let today = calendar.epochDay(for: now)

        let overdueLow = Fixture.task(
            "Overdue low",
            priority: .low,
            day: today,
            due: Fixture.date("2026-03-01 10:00", calendar: calendar)
        )
        let criticalToday = Fixture.task("Critical today", priority: .critical, day: today)
        let running = Fixture.task("Running", priority: .medium, status: .inProgress, day: today)
        let normal = Fixture.task("Normal", priority: .medium, day: today)

        let ordered = scheduler.activeOrder([normal, criticalToday, overdueLow, running])
        #expect(ordered.first?.title == "Running")
        #expect(ordered[1].title == "Overdue low")
        #expect(ordered.last?.title == "Normal")
    }

    @Test("Health is derived from dates, and completed work is never overdue")
    func health() {
        let now = Fixture.date("2026-03-02 10:00", calendar: calendar)
        let scheduler = TaskScheduler(
            timeSource: FixedTimeSource(now: now, calendar: calendar),
            settings: .default
        )
        let today = calendar.epochDay(for: now)

        let overdue = Fixture.task("Late", day: today, due: Fixture.date("2026-03-01 09:00", calendar: calendar))
        #expect(scheduler.health(of: overdue) == .overdue)

        let delayed = Fixture.task("Yesterday's work", day: today.adding(days: -1))
        #expect(scheduler.health(of: delayed) == .delayed)

        let soon = Fixture.task("Soon", day: today, due: Fixture.date("2026-03-02 10:20", calendar: calendar))
        #expect(scheduler.health(of: soon) == .dueSoon)

        var done = overdue
        done.status = .completed
        done.completedAt = now
        #expect(scheduler.health(of: done) == .done)
        #expect(!done.isOverdue(at: now, calendar: calendar))
    }

    @Test("Today Planning sorts open work into its review buckets")
    func todayPlanningBuckets() {
        let now = Fixture.date("2026-03-03 08:30", calendar: calendar)
        let today = calendar.epochDay(for: now)
        let builder = TodayPlanBuilder(settings: .default, calendar: calendar)

        let carried = Fixture.task("Yesterday leftover", day: today.adding(days: -1))
        let dueToday = Fixture.task("Due today", day: nil, due: Fixture.date("2026-03-03 16:00", calendar: calendar))
        let high = Fixture.task("Unplanned high", priority: .high, status: .backlog)
        var recurring = Fixture.task("Database health check", day: today)
        recurring.templateID = TemplateID()
        let upcoming = Fixture.task("Next week", due: Fixture.date("2026-03-06 12:00", calendar: calendar))

        let proposal = builder.build(
            day: today,
            openTasks: [carried, dueToday, high, recurring, upcoming],
            recommendations: [],
            now: now
        )
        #expect(proposal.carriedOver.map(\.title) == ["Yesterday leftover"])
        #expect(proposal.dueToday.map(\.title) == ["Due today"])
        #expect(proposal.highPriority.map(\.title) == ["Unplanned high"])
        #expect(proposal.recurringDue.map(\.title) == ["Database health check"])
        #expect(proposal.upcomingDeadlines.map(\.title) == ["Next week"])
        // Nothing is counted twice.
        #expect(proposal.suggestionCount == 5)
    }

    @Test("At 16:20 in an 8–5 day, only 40 minutes of the day are actually left")
    func remainingCapacityMidAfternoon() {
        var settings = AppSettings.default
        settings.workdayStartMinutes = 8 * 60
        settings.workdayEndMinutes = 17 * 60
        let planner = WorkloadPlanner(settings: settings, calendar: calendar)
        let now = Fixture.date("2026-03-02 16:20", calendar: calendar)
        let today = calendar.epochDay(for: now)

        let short = Fixture.task("Reply to emails", day: today, estimate: 20)
        let long = Fixture.task("Write the quarterly report", priority: .high, day: today, estimate: 90)
        let tasks = [short, long]

        let capacity = planner.remainingCapacity(openTasksInPlanOrder: tasks, now: now)
        #expect(capacity.hasWorkdayStarted)
        #expect(!capacity.hasWorkdayEnded)
        #expect(capacity.remainingMinutes == 40)
        #expect(capacity.remainingPlannedMinutes == 110)
        #expect(capacity.isOverCapacity)
        #expect(capacity.overflowMinutes == 70)
        // The short task fits inside what's left; the 90-minute one does not.
        #expect(capacity.fittingTaskIDs == [short.id])
        #expect(capacity.atRiskTaskIDs == [long.id])
    }

    @Test("Before the workday starts, the whole day is still available")
    func remainingCapacityBeforeStart() {
        let settings = AppSettings.default // 09:00–17:00
        let planner = WorkloadPlanner(settings: settings, calendar: calendar)
        let now = Fixture.date("2026-03-02 07:30", calendar: calendar)
        let today = calendar.epochDay(for: now)
        let task = Fixture.task("Standup", day: today, estimate: 30)

        let capacity = planner.remainingCapacity(openTasksInPlanOrder: [task], now: now)
        #expect(!capacity.hasWorkdayStarted)
        #expect(!capacity.hasWorkdayEnded)
        #expect(capacity.remainingMinutes == 480) // the full 09:00–17:00 day
        #expect(!capacity.isOverCapacity)
    }

    @Test("After the workday ends, nothing is left and every open task is at risk")
    func remainingCapacityAfterEnd() {
        let settings = AppSettings.default // 09:00–17:00
        let planner = WorkloadPlanner(settings: settings, calendar: calendar)
        let now = Fixture.date("2026-03-02 19:00", calendar: calendar)
        let today = calendar.epochDay(for: now)
        let task = Fixture.task("Still open", day: today, estimate: 15)

        let capacity = planner.remainingCapacity(openTasksInPlanOrder: [task], now: now)
        #expect(capacity.hasWorkdayStarted)
        #expect(capacity.hasWorkdayEnded)
        #expect(capacity.remainingMinutes == 0)
        #expect(capacity.fittingTaskIDs.isEmpty)
        #expect(capacity.atRiskTaskIDs == [task.id])
    }

    @Test("Completed and cancelled tasks never count against the time that's left")
    func remainingCapacityIgnoresClosedTasks() {
        let settings = AppSettings.default
        let planner = WorkloadPlanner(settings: settings, calendar: calendar)
        let now = Fixture.date("2026-03-02 16:30", calendar: calendar)
        let today = calendar.epochDay(for: now)

        var done = Fixture.task("Shipped already", day: today, estimate: 180)
        done.status = .completed
        let open = Fixture.task("Still going", day: today, estimate: 10)

        let capacity = planner.remainingCapacity(openTasksInPlanOrder: [done, open], now: now)
        #expect(capacity.remainingPlannedMinutes == 10)
        #expect(capacity.fittingTaskIDs == [open.id])
    }
}

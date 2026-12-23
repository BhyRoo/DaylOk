import Foundation
import os
import Domain

/// Everything the Morning Planning, Today and Daily Review screens need.
///
/// It reads through the repositories and runs the domain planners; it holds no
/// state of its own, so two screens showing the same day can never disagree.
public struct PlanningService: Sendable {
    private let logger = Logger(subsystem: "com.kynora.app", category: "planning")
    private let tasks: any TaskRepository
    private let sessions: any WorkSessionRepository
    private let notes: any NoteRepository
    private let plans: any DailyPlanRepository
    private let writer: any PersistenceWriting
    private let reminders: any ReminderPlanning
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding

    public init(
        tasks: any TaskRepository,
        sessions: any WorkSessionRepository,
        notes: any NoteRepository,
        plans: any DailyPlanRepository,
        writer: any PersistenceWriting,
        reminders: any ReminderPlanning,
        timeSource: any TimeSource,
        settings: any SettingsProviding
    ) {
        self.tasks = tasks
        self.sessions = sessions
        self.notes = notes
        self.plans = plans
        self.writer = writer
        self.reminders = reminders
        self.timeSource = timeSource
        self.settings = settings
    }

    private var calendar: Calendar { timeSource.calendar }
    private var lifecycle: TaskLifecycle { TaskLifecycle(calendar: calendar) }

    // MARK: - Reading a day

    public func tasks(on day: EpochDay) async throws -> [WorkTask] {
        let planned = try await tasks.tasks(matching: .planned(on: day))
        return TaskScheduler(timeSource: timeSource, settings: settings.current).activeOrder(planned)
    }

    public func openTasks() async throws -> [WorkTask] {
        try await tasks.tasks(matching: .open())
    }

    public func todayPlanProposal(
        for day: EpochDay,
        recommendations: [RecurrenceRecommendation] = []
    ) async throws -> TodayPlanProposal {
        let builder = TodayPlanBuilder(settings: settings.current, calendar: calendar)
        return builder.build(
            day: day,
            openTasks: try await openTasks(),
            recommendations: recommendations,
            now: timeSource.now
        )
    }

    /// Story points per working day over the recent past, and today's
    /// planned and finished points against it.
    public func velocity(for day: EpochDay) async throws -> Velocity {
        let completed = try await tasks.tasks(matching: TaskQuery(
            statuses: [.completed],
            plannedDayRange: day.adding(days: -60).value...day.value
        ))
        return VelocityCalculator.velocity(
            day: day,
            completed: completed,
            planned: try await self.tasks(on: day),
            settings: settings.current,
            calendar: calendar
        )
    }

    /// Only meaningful for today: how much of the working day is actually
    /// left right now, and whether what's still open will fit in it.
    public func remainingCapacityToday() async throws -> RemainingCapacity {
        let planner = WorkloadPlanner(settings: settings.current, calendar: calendar)
        let scheduler = TaskScheduler(timeSource: timeSource, settings: settings.current)
        let openToday = scheduler.activeOrder(try await tasks(on: timeSource.today).filter(\.status.isOpen))
        let hours = try await workingHours(for: timeSource.today)
        return planner.remainingCapacity(openTasksInPlanOrder: openToday, now: timeSource.now, hours: hours)
    }

    public func workload(for day: EpochDay) async throws -> (workload: Workload, warnings: [PlanWarning]) {
        let planner = WorkloadPlanner(settings: settings.current, calendar: calendar)
        let dayTasks = try await tasks(on: day)
        let plan = try await plans.plan(day: day)
        let range = calendar.date(from: day)...calendar.date(from: day.adding(days: 1))
        let daySessions = try await sessions.sessions(in: range)

        let workload = planner.workload(
            day: day,
            tasks: dayTasks,
            sessions: daySessions,
            capacityOverride: plan?.capacityMinutes,
            now: timeSource.now
        )
        return (workload, planner.warnings(day: day, tasks: dayTasks, workload: workload, now: timeSource.now))
    }

    // MARK: - Editing a plan

    /// Puts a task on a day. Carrying over from an earlier day is recorded as
    /// such, with the reason the user gave.
    @discardableResult
    public func addToPlan(
        _ taskID: TaskID,
        day: EpochDay,
        reason: String? = nil
    ) async throws -> WorkTask {
        guard let task = try await liveTask(taskID) else {
            throw DomainError.notFound(entity: "Task", id: taskID.rawValue)
        }
        let isCarryOver = task.plannedDay.map { $0 < day } ?? false
        var mutation = try lifecycle.reschedule(
            task,
            to: day,
            at: timeSource.now,
            reason: reason,
            isCarryOver: isCarryOver
        )
        mutation.task.planOrder = try await nextPlanOrder(day: day)
        try await writer.commit(tasks: [mutation.task], events: mutation.events)
        await reminders.reschedule(for: mutation.task)
        return mutation.task
    }

    /// Takes a task off a day without destroying anything: it returns to the
    /// Backlog with its history intact. The status change goes through
    /// `TaskLifecycle`, so the timeline records it.
    public func removeFromPlan(_ taskID: TaskID) async throws {
        guard let task = try await liveTask(taskID) else { return }
        let mutation = try lifecycle.unplan(task, at: timeSource.now)
        try await writer.commit(ChangeSet(tasks: [mutation.task], events: mutation.events))
        await reminders.reschedule(for: mutation.task)
    }

    /// Persists the execution order the user arranged.
    public func reorder(_ orderedIDs: [TaskID], on day: EpochDay) async throws {
        var updated: [WorkTask] = []
        for (index, id) in orderedIDs.enumerated() {
            guard var task = try await liveTask(id) else { continue }
            guard task.planOrder != index else { continue }
            task.planOrder = index
            task.updatedAt = timeSource.now
            updated.append(task)
        }
        guard !updated.isEmpty else { return }
        try await writer.commit(tasks: updated)
    }

    public func setScheduledStart(_ taskID: TaskID, minutes: Int?) async throws {
        guard var task = try await liveTask(taskID) else { return }
        task.scheduledStartMinutes = minutes
        task.updatedAt = timeSource.now
        try await writer.commit(tasks: [task])
        await reminders.reschedule(for: task)
    }

    public func setEstimate(_ taskID: TaskID, minutes: Int?) async throws {
        guard var task = try await liveTask(taskID) else { return }
        task.estimatedMinutes = minutes
        task.updatedAt = timeSource.now
        try await writer.commit(tasks: [task])
        await reminders.reschedule(for: task)
    }

    /// Commits the day. Confirmation is recorded, never inferred.
    ///
    /// The plan and the promotion of its Backlog tasks to `.planned` are one
    /// commit, so a failure can never leave a confirmed day with unplanned work.
    @discardableResult
    public func confirmPlan(day: EpochDay, capacityMinutes: Int? = nil) async throws -> DailyPlan {
        let now = timeSource.now
        var plan = try await plans.plan(day: day)
            ?? DailyPlan(day: day, capacityMinutes: settings.current.dailyCapacityMinutes)
        if let capacityMinutes { plan.capacityMinutes = capacityMinutes }
        plan.confirmedAt = now

        // Everything on a confirmed day is formally planned.
        var changes = ChangeSet(plans: [plan])
        for task in try await tasks(on: day) where task.status == .backlog {
            changes.record(
                try lifecycle.transition(task, to: .planned, at: now, detail: "Plan confirmed"),
                now: now
            )
        }
        try await writer.commit(changes)
        await reminders.planChanged(on: day)
        logger.info("Plan confirmed for day \(day.value)")
        return plan
    }

    public func plan(for day: EpochDay) async throws -> DailyPlan? {
        try await plans.plan(day: day)
    }

    /// The day's working hours: its plan's own, or the settings' default.
    public func workingHours(for day: EpochDay) async throws -> WorkingHours {
        try await plans.plan(day: day)?.workingHours(settings: settings.current)
            ?? WorkingHours(settings: settings.current)
    }

    /// Moves one day's hours (a late start, a longer day) and allows overtime
    /// on it; `nil` returns the day to the settings. Capacity follows.
    @discardableResult
    public func setWorkingHours(_ hours: WorkingHours?, for day: EpochDay) async throws -> DailyPlan {
        var plan = try await plans.plan(day: day)
            ?? DailyPlan(day: day, capacityMinutes: settings.current.dailyCapacityMinutes)
        plan.setWorkingHours(hours, settings: settings.current)
        try await writer.commit(plans: [plan])
        await reminders.planChanged(on: day)
        return plan
    }

    public func setCapacity(_ minutes: Int, for day: EpochDay) async throws {
        var plan = try await plans.plan(day: day) ?? DailyPlan(day: day, capacityMinutes: minutes)
        plan.capacityMinutes = minutes
        try await writer.commit(plans: [plan])
    }

    // MARK: - Daily review

    public func review(for day: EpochDay) async throws -> DailyReview {
        let builder = DailyReviewBuilder(settings: settings.current, calendar: calendar)
        let range = calendar.date(from: day)...calendar.date(from: day.adding(days: 1))
        return builder.build(
            day: day,
            tasks: try await tasks.tasks(matching: .planned(on: day)),
            sessions: try await sessions.sessions(in: range),
            notes: try await notes.notes(day: day),
            plan: try await plans.plan(day: day),
            now: timeSource.now
        )
    }

    public func saveReview(day: EpochDay, summary: String, blockers: String) async throws {
        var plan = try await plans.plan(day: day)
            ?? DailyPlan(day: day, capacityMinutes: settings.current.dailyCapacityMinutes)
        plan.summary = summary
        plan.blockers = blockers
        plan.reviewedAt = timeSource.now

        var newNotes: [Note] = []
        if !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            newNotes.append(Note(day: day, kind: .dailySummary, body: summary, createdAt: timeSource.now))
        }
        if !blockers.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            newNotes.append(Note(day: day, kind: .blocker, body: blockers, createdAt: timeSource.now))
        }
        try await writer.commit(notes: newNotes, plans: [plan])
    }

    /// Moves unfinished work to another day. Nothing is deleted and the delay
    /// reason is kept with the task.
    public func carryOver(_ taskIDs: [TaskID], to day: EpochDay, reason: String?) async throws {
        var updated: [WorkTask] = []
        var events: [TaskEvent] = []
        var order = try await nextPlanOrder(day: day)
        for id in taskIDs {
            guard let task = try await liveTask(id), task.status.isOpen else { continue }
            var mutation = try lifecycle.reschedule(
                task,
                to: day,
                at: timeSource.now,
                reason: reason,
                isCarryOver: true
            )
            mutation.task.planOrder = order
            order += 1
            updated.append(mutation.task)
            events.append(contentsOf: mutation.events)
        }
        guard !updated.isEmpty else { return }
        try await writer.commit(tasks: updated, events: events)
        for task in updated { await reminders.reschedule(for: task) }
        logger.info("Carried \(updated.count) task(s) over to day \(day.value)")
    }

    private func nextPlanOrder(day: EpochDay) async throws -> Int {
        let existing = try await tasks.tasks(matching: .planned(on: day))
        return (existing.map(\.planOrder).max() ?? -1) + 1
    }

    /// A task that is not in the Trash. Planning never touches deleted work,
    /// even when a stale screen still shows it.
    private func liveTask(_ id: TaskID) async throws -> WorkTask? {
        guard let task = try await tasks.task(id: id), !task.isTrashed else { return nil }
        return task
    }
}

import Foundation
import Testing
@testable import Domain
@testable import Persistence
@testable import Services

/// Regression tests for the code-review backlog (T8–T11, T19, T20, T23).
@Suite("Review fixes")
struct ReviewFixTests {
    private func makeEnvironment(
        at date: String = "2026-03-02 08:30"
    ) async throws -> (environment: AppEnvironment, clock: MutableClock, notifications: RecordingNotificationService) {
        let clock = MutableClock(now: TestSupport.date(date), calendar: TestSupport.calendar)
        let notifications = RecordingNotificationService()
        let environment = try await AppEnvironment.inMemory(
            timeSource: clock,
            notifications: notifications
        )
        return (environment, clock, notifications)
    }

    // MARK: - T8

    @Test("Deleting a task withdraws its pending notifications")
    func deleteCancelsNotifications() async throws {
        let (environment, _, notifications) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Deploy release !critical today at 14:00 ~1h")
        #expect(notifications.pending.contains { $0.taskID == task.id })

        try await environment.tasks.delete(task.id)

        #expect(notifications.pending.isEmpty)
        #expect(try await environment.stack.tasks.task(id: task.id) == nil)
    }

    @Test("Deleting a template's future occurrences withdraws their notifications")
    func templateDeleteCancelsNotifications() async throws {
        let (environment, _, notifications) = try await makeEnvironment()
        let template = try await environment.recurring.createTemplate(
            title: "Standup",
            categoryID: nil,
            priority: .high,
            estimatedMinutes: 15,
            rule: .weekdays,
            startMinutes: 10 * 60
        )
        let generated = try await environment.stack.tasks.tasks(matching: TaskQuery(templateID: template.id))
        let today = environment.timeSource.today
        let future = generated.filter { $0.plannedDay.map { $0 > today } ?? false }
        #expect(!future.isEmpty)
        #expect(notifications.pending.contains { request in future.contains { $0.id == request.taskID } })

        try await environment.recurring.delete(template.id, removeFutureOccurrences: true)

        #expect(!notifications.pending.contains { request in future.contains { $0.id == request.taskID } })
        for task in future {
            #expect(try await environment.stack.tasks.task(id: task.id) == nil)
        }
    }

    // MARK: - T9

    @Test("An overdue task is notified once per day, even after the notification was delivered")
    func overdueNotifiedOnce() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Send compliance report !high today ~30m")
        try await environment.tasks.edit(task.id, TaskPatch(dueAt: TestSupport.date("2026-03-02 10:00")))

        clock.set("2026-03-02 11:00")
        _ = await environment.overdueMonitor.check()
        let first = notifications.pending.filter { $0.identifier.hasPrefix("overdue-") }
        #expect(first.count == 1)

        // The system shows it and drops it from the pending queue.
        await notifications.cancel(identifiers: first.map(\.identifier))

        clock.set("2026-03-02 11:30")
        _ = await environment.overdueMonitor.check()
        #expect(!notifications.pending.contains { $0.identifier.hasPrefix("overdue-") })

        // The delivery is recorded, and kept across reminder re-planning.
        _ = try await environment.tasks.changePriority(task.id, to: .critical)
        _ = await environment.overdueMonitor.check()
        #expect(!notifications.pending.contains { $0.identifier.hasPrefix("overdue-") })
        let recorded = try await environment.stack.reminders.reminders(taskID: task.id)
            .filter { $0.kind == .overdue && $0.deliveredAt != nil }
        #expect(recorded.count == 1)

        // A new day is a new nudge.
        clock.set("2026-03-03 09:00")
        _ = await environment.overdueMonitor.check()
        #expect(notifications.pending.filter { $0.identifier.hasPrefix("overdue-") }.count == 1)
    }

    // MARK: - T10 / T23

    @Test("Concurrent starts can never exceed the running limit")
    func concurrentStartsRespectLimit() async throws {
        let (environment, _, _) = try await makeEnvironment()
        let first = try await environment.tasks.quickCapture("Already running")
        _ = try await environment.tasks.start(first.id)

        var others: [TaskID] = []
        for index in 0..<4 {
            others.append(try await environment.tasks.quickCapture("Contender \(index)").id)
        }

        let service = environment.tasks
        let outcomes = await withTaskGroup(of: Bool.self) { group in
            for id in others {
                group.addTask {
                    do {
                        _ = try await service.start(id)
                        return true
                    } catch is RunningLimitReached {
                        return false
                    } catch {
                        Issue.record("Unexpected error: \(error)")
                        return false
                    }
                }
            }
            return await group.reduce(into: [Bool]()) { $0.append($1) }
        }

        #expect(outcomes.filter { $0 }.count == 1)
        let running = try await environment.stack.sessions.runningSessions()
        #expect(running.count == ConcurrencyPolicy.maxRunningTasks)
    }

    @Test("Starting the same task twice at once opens a single session")
    func concurrentStartsOfSameTask() async throws {
        let (environment, _, _) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Only once")
        let service = environment.tasks
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask { _ = try await service.start(task.id) }
            }
            try await group.waitForAll()
        }
        #expect(try await environment.stack.sessions.runningSessions().count == 1)
    }

    @Test("Naming a task that is not running in `stopping:` changes nothing")
    func invalidStoppingLeavesEverythingRunning() async throws {
        let (environment, _, _) = try await makeEnvironment()
        let first = try await environment.tasks.quickCapture("First")
        let second = try await environment.tasks.quickCapture("Second")
        let third = try await environment.tasks.quickCapture("Third")
        let bystander = try await environment.tasks.quickCapture("Not running")
        _ = try await environment.tasks.start(first.id)
        _ = try await environment.tasks.start(second.id)

        await #expect(throws: DomainError.self) {
            try await environment.tasks.start(third.id, stopping: bystander.id)
        }

        #expect(try await environment.tasks.runningTasks().map(\.task.id) == [first.id, second.id])
        #expect(try await environment.stack.tasks.task(id: first.id)?.status == .inProgress)
        #expect(try await environment.stack.tasks.task(id: second.id)?.status == .inProgress)
        #expect(try await environment.stack.tasks.task(id: third.id)?.status != .inProgress)
    }

    @Test("Stopping one task to start another is a single atomic step")
    func stoppingAndStartingTogether() async throws {
        let (environment, _, _) = try await makeEnvironment()
        let first = try await environment.tasks.quickCapture("First")
        let second = try await environment.tasks.quickCapture("Second")
        let third = try await environment.tasks.quickCapture("Third")
        _ = try await environment.tasks.start(first.id)
        _ = try await environment.tasks.start(second.id)

        _ = try await environment.tasks.start(third.id, stopping: second.id)

        #expect(try await environment.tasks.runningTasks().map(\.task.id) == [first.id, third.id])
        #expect(try await environment.stack.tasks.task(id: second.id)?.status == .paused)
    }

    @Test("A task left in progress without a session can be started")
    func inProgressWithoutSessionStarts() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let orphan = WorkTask(
            title: "Left running before a crash",
            status: .inProgress,
            plannedDay: clock.today,
            createdAt: clock.now,
            updatedAt: clock.now
        )
        try await environment.stack.tasks.save(orphan)
        #expect(try await environment.tasks.runningTasks().isEmpty)

        let started = try await environment.tasks.start(orphan.id)

        #expect(started.status == .inProgress)
        #expect(try await environment.tasks.runningTasks().map(\.task.id) == [orphan.id])
        #expect(try await environment.tasks.timeline(orphan.id).contains { $0.kind == .sessionStarted })
    }

    @Test("The running limit is an injected policy")
    func injectedPolicy() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        let service = TaskService(
            tasks: environment.stack.tasks,
            categories: environment.stack.categories,
            sessions: environment.stack.sessions,
            events: environment.stack.events,
            notes: environment.stack.notes,
            templates: environment.stack.templates,
            writer: environment.stack.writer,
            reminders: environment.reminders,
            attachments: environment.attachments,
            timeSource: clock,
            settings: environment.settingsBox,
            concurrency: ConcurrencyPolicy(limit: 1)
        )
        _ = notifications
        let first = try await service.quickCapture("One")
        let second = try await service.quickCapture("Two")
        _ = try await service.start(first.id)
        await #expect(throws: RunningLimitReached.self) {
            try await service.start(second.id)
        }
        #expect(service.maxRunningTasks == 1)
    }

    @Test("ConcurrencyPolicy decides purely from the running set")
    func concurrencyPolicyRules() {
        let policy = ConcurrencyPolicy(limit: 2)
        let a = TaskID(), b = TaskID(), c = TaskID(), d = TaskID()

        #expect(policy.decide(starting: a, running: [], stopping: nil) == .start(stopping: nil))
        #expect(policy.decide(starting: a, running: [a, b], stopping: nil) == .alreadyRunning)
        #expect(policy.decide(starting: c, running: [a], stopping: nil) == .start(stopping: nil))
        #expect(policy.decide(starting: c, running: [a, b], stopping: nil) == .limitReached(running: [a, b]))
        #expect(policy.decide(starting: c, running: [a, b], stopping: b) == .start(stopping: b))
        #expect(policy.decide(starting: c, running: [a, b], stopping: d) == .stoppingNotRunning(d))
        #expect(policy.decide(starting: c, running: [a, b], stopping: c) == .limitReached(running: [a, b]))
        // Duplicate sessions for one task count once.
        #expect(policy.decide(starting: c, running: [a, a], stopping: nil) == .start(stopping: nil))
        #expect(policy.canStart(runningCount: 1))
        #expect(!policy.canStart(runningCount: 2))
        #expect(ConcurrencyPolicy(limit: 0).limit == 1)
        #expect(ConcurrencyPolicy.default.limit == ConcurrencyPolicy.maxRunningTasks)
    }

    // MARK: - T11 / T19

    @Test("Confirming a plan writes the plan, the promoted tasks and their events in one commit")
    func confirmPlanIsOneCommit() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let today = clock.today
        let backlog = WorkTask(title: "On the day but still backlog", status: .backlog, plannedDay: today)
        try await environment.stack.tasks.save(backlog)

        let writer = RecordingWriter(base: environment.stack.writer)
        let planning = makePlanning(environment, clock: clock, writer: writer)

        _ = try await planning.confirmPlan(day: today)

        let commits = writer.commits
        #expect(commits.count == 1)
        #expect(commits.first?.plans.count == 1)
        #expect(commits.first?.tasks.map(\.id) == [backlog.id])
        #expect(commits.first?.events.contains { $0.kind == .statusChanged && $0.toStatus == .planned } == true)
        #expect(try await environment.stack.tasks.task(id: backlog.id)?.status == .planned)
    }

    @Test("A failed plan confirmation leaves nothing half-written")
    func confirmPlanFailureWritesNothing() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let today = clock.today
        let backlog = WorkTask(title: "On the day but still backlog", status: .backlog, plannedDay: today)
        try await environment.stack.tasks.save(backlog)

        let writer = RecordingWriter(base: environment.stack.writer, failing: true)
        let planning = makePlanning(environment, clock: clock, writer: writer)

        await #expect(throws: DomainError.self) {
            try await planning.confirmPlan(day: today)
        }
        #expect(try await environment.stack.plans.plan(day: today) == nil)
        #expect(try await environment.stack.tasks.task(id: backlog.id)?.status == .backlog)
    }

    @Test("A precondition that fails rolls the whole change set back")
    func preconditionRollsBack() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let task = WorkTask(title: "Never written", createdAt: clock.now, updatedAt: clock.now)
        let changes = ChangeSet(
            tasks: [task],
            sessions: [
                WorkSession(taskID: task.id, startedAt: clock.now),
                WorkSession(taskID: task.id, startedAt: clock.now),
            ],
            preconditions: [.singleOpenSession(task.id)]
        )
        await #expect(throws: PreconditionFailed(.singleOpenSession(task.id))) {
            try await environment.stack.writer.commit(changes)
        }
        #expect(try await environment.stack.tasks.task(id: task.id) == nil)
        #expect(try await environment.stack.sessions.runningSessions().isEmpty)
    }

    // MARK: - T20

    @Test("Removing a task from the plan goes through the lifecycle")
    func removeFromPlanRecordsStatusChange() async throws {
        let (environment, _, notifications) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Planned work !high today at 14:00 ~1h")
        #expect(task.status == .planned)

        try await environment.planning.removeFromPlan(task.id)

        let stored = try #require(try await environment.stack.tasks.task(id: task.id))
        #expect(stored.status == .backlog)
        #expect(stored.plannedDay == nil)
        #expect(stored.scheduledStartMinutes == nil)
        let timeline = try await environment.tasks.timeline(task.id)
        #expect(timeline.contains { $0.kind == .statusChanged && $0.toStatus == .backlog })
        #expect(!notifications.pending.contains { $0.taskID == task.id && $0.title.hasPrefix("Time to start") })
    }

    @Test("Edits change only editable fields; day and priority changes reach the timeline")
    func patchEditsOnlyEditableFields() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Write report today ~1h")

        let edited = try await environment.tasks.edit(
            task.id,
            TaskPatch(
                title: "  Write the quarterly report ",
                priority: .high,
                plannedDay: .some(clock.today.adding(days: 1)),
                estimatedMinutes: .some(nil)
            )
        )
        #expect(edited.title == "Write the quarterly report")
        #expect(edited.priority == .high)
        #expect(edited.plannedDay == clock.today.adding(days: 1))
        #expect(edited.estimatedMinutes == nil)
        let kinds = try await environment.tasks.timeline(task.id).map(\.kind)
        #expect(kinds.contains(.priorityChanged))
        #expect(kinds.contains(.rescheduled))

        await #expect(throws: DomainError.self) {
            try await environment.tasks.edit(task.id, TaskPatch(title: "   "))
        }

        // The legacy whole-task update ignores lifecycle fields.
        var smuggled = edited
        smuggled.status = .completed
        smuggled.completionPercent = 100
        smuggled.details = "Numbers from finance"
        try await legacyUpdate(environment, smuggled)
        let stored = try #require(try await environment.stack.tasks.task(id: task.id))
        #expect(stored.status == .planned)
        #expect(stored.completionPercent == 0)
        #expect(stored.details == "Numbers from finance")
    }

    @available(*, deprecated)
    private func legacyUpdate(_ environment: AppEnvironment, _ task: WorkTask) async throws {
        try await environment.tasks.update(task)
    }

    // MARK: - Helpers

    private func makePlanning(
        _ environment: AppEnvironment,
        clock: MutableClock,
        writer: any PersistenceWriting
    ) -> PlanningService {
        PlanningService(
            tasks: environment.stack.tasks,
            sessions: environment.stack.sessions,
            notes: environment.stack.notes,
            plans: environment.stack.plans,
            writer: writer,
            reminders: environment.reminders,
            timeSource: clock,
            settings: environment.settingsBox
        )
    }
}

/// Forwards to a real writer while recording every unit of work it receives.
final class RecordingWriter: PersistenceWriting, @unchecked Sendable {
    private let lock = NSLock()
    private let base: any PersistenceWriting
    private let failing: Bool
    private var recorded: [ChangeSet] = []

    init(base: any PersistenceWriting, failing: Bool = false) {
        self.base = base
        self.failing = failing
    }

    var commits: [ChangeSet] { lock.withLock { recorded } }

    func commit(_ changes: ChangeSet) async throws {
        lock.withLock { recorded.append(changes) }
        if failing { throw DomainError.persistence("Simulated failure") }
        try await base.commit(changes)
    }
}

import Foundation
import Testing
@testable import Domain
@testable import Persistence
@testable import Services

/// End-to-end tests over the real services and a real (in-memory) database.
/// With no Xcode on this machine there is no XCUITest; these cover the same
/// critical journeys at the layer directly beneath the views.
@Suite("Workflows")
struct WorkflowTests {
    private func makeEnvironment(
        at date: String = "2026-03-02 08:30",
        settings: AppSettings = .default
    ) async throws -> (environment: AppEnvironment, clock: MutableClock, notifications: RecordingNotificationService) {
        let calendar = TestSupport.calendar
        let clock = MutableClock(now: TestSupport.date(date), calendar: calendar)
        let notifications = RecordingNotificationService()
        let environment = try await AppEnvironment.inMemory(
            timeSource: clock,
            settings: settings,
            notifications: notifications
        )
        return (environment, clock, notifications)
    }

    @Test("Capture to completion: one line in, full history out")
    func captureToCompletion() async throws {
        let (environment, clock, _) = try await makeEnvironment()

        let task = try await environment.tasks.quickCapture("Check PostgreSQL replication status today ~15m")
        #expect(task.title == "Check PostgreSQL replication status")
        #expect(task.estimatedMinutes == 15)
        #expect(task.plannedDay == clock.today)
        #expect(task.status == .planned)

        clock.advance(minutes: 30)
        _ = try await environment.tasks.start(task.id)
        clock.advance(minutes: 10)
        try await environment.tasks.addProgressNote(task.id, body: "Replica 2 lag at 3s")
        clock.advance(minutes: 5)
        let completed = try await environment.tasks.complete(task.id, note: "All replicas healthy")

        #expect(completed.status == .completed)
        #expect(completed.completionPercent == 100)

        let sessions = try await environment.tasks.sessions(for: task.id)
        #expect(sessions.count == 1)
        #expect(sessions[0].seconds(now: clock.now) == 15 * 60)

        let timeline = try await environment.tasks.timeline(task.id)
        #expect(timeline.map(\.kind).contains(.created))
        #expect(timeline.map(\.kind).contains(.progressNote))
        #expect(timeline.map(\.kind).contains(.sessionStopped))
        #expect(try await environment.tasks.notes(for: task.id).count == 1)
    }

    @Test("Two tasks can run at once; a third is refused until one is stopped")
    func atMostTwoTasksRun() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let first = try await environment.tasks.quickCapture("Write migration script")
        let second = try await environment.tasks.quickCapture("Investigate alert")
        let third = try await environment.tasks.quickCapture("Review pull request")

        _ = try await environment.tasks.start(first.id)
        clock.advance(minutes: 20)
        _ = try await environment.tasks.start(second.id)

        // Both keep running: starting the second no longer pauses the first.
        var running = try await environment.tasks.runningTasks().map(\.task.id)
        #expect(running == [first.id, second.id])

        // A third start is refused, and nothing is changed by the refusal.
        await #expect(throws: RunningLimitReached.self) {
            try await environment.tasks.start(third.id)
        }
        #expect(try await environment.tasks.runningTasks().count == 2)

        // Naming a running task to stop makes room for the new one.
        clock.advance(minutes: 10)
        _ = try await environment.tasks.start(third.id, stopping: first.id)
        running = try await environment.tasks.runningTasks().map(\.task.id)
        #expect(running == [second.id, third.id])

        let firstSessions = try await environment.tasks.sessions(for: first.id)
        #expect(firstSessions.count == 1)
        #expect(firstSessions[0].seconds(now: clock.now) == 30 * 60)
        #expect(try await environment.stack.tasks.task(id: first.id)?.status == .paused)
    }

    @Test("Pausing the older of two running tasks closes its own session")
    func pausingClosesTheRightSession() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let first = try await environment.tasks.quickCapture("Write migration script")
        let second = try await environment.tasks.quickCapture("Investigate alert")

        _ = try await environment.tasks.start(first.id)
        clock.advance(minutes: 5)
        _ = try await environment.tasks.start(second.id)
        clock.advance(minutes: 5)
        _ = try await environment.tasks.complete(first.id)

        #expect(try await environment.tasks.sessions(for: first.id).allSatisfy { $0.endedAt != nil })
        #expect(try await environment.tasks.sessions(for: second.id).contains { $0.isRunning })
        #expect(try await environment.tasks.runningTasks().map(\.task.id) == [second.id])
    }

    @Test("Today Planning, workload warnings and plan confirmation")
    func todayPlanning() async throws {
        var settings = AppSettings.default
        settings.maxCriticalTasksPerDay = 1
        let (environment, clock, _) = try await makeEnvironment(settings: settings)
        let today = clock.today

        let yesterday = try await environment.tasks.quickCapture("Finish incident report !high ~3h")
        _ = try await environment.tasks.reschedule(yesterday.id, to: today.adding(days: -1))
        let criticalA = try await environment.tasks.quickCapture("Restore backup !critical ~3h")
        let criticalB = try await environment.tasks.quickCapture("Patch gateway !critical ~3h")

        let proposal = try await environment.planning.todayPlanProposal(for: today)
        #expect(proposal.carriedOver.map(\.id).contains(yesterday.id))
        #expect(proposal.highPriority.count == 2)

        for task in [yesterday, criticalA, criticalB] {
            _ = try await environment.planning.addToPlan(task.id, day: today, reason: "Planned this morning")
        }

        let (workload, warnings) = try await environment.planning.workload(for: today)
        #expect(workload.plannedMinutes == 540)
        #expect(workload.isOverloaded) // 9h of work in an 8h day
        #expect(warnings.contains { $0.kind == .overloaded })
        #expect(warnings.contains { $0.kind == .tooManyCritical })

        let plan = try await environment.planning.confirmPlan(day: today)
        #expect(plan.isConfirmed)
        let planned = try await environment.planning.tasks(on: today)
        #expect(planned.count == 3)
        #expect(planned.allSatisfy { $0.status == .planned })
        // The carried-over task kept its history.
        #expect(planned.first { $0.id == yesterday.id }?.carriedOverCount == 1)
    }

    @Test("Today Planning reports how much of the real day is left, through the real service")
    func remainingCapacityThroughPlanningService() async throws {
        var settings = AppSettings.default
        settings.workdayStartMinutes = 8 * 60
        settings.workdayEndMinutes = 17 * 60
        let (environment, clock, _) = try await makeEnvironment(at: "2026-03-02 09:00", settings: settings)
        let today = clock.today

        let quick = try await environment.tasks.quickCapture("Reply to emails today ~20m")
        let long = try await environment.tasks.quickCapture("Write the quarterly report !high today ~90m")
        _ = try await environment.planning.addToPlan(quick.id, day: today)
        _ = try await environment.planning.addToPlan(long.id, day: today)

        clock.set("2026-03-02 16:20")
        let capacity = try await environment.planning.remainingCapacityToday()
        #expect(capacity.remainingMinutes == 40)
        #expect(capacity.atRiskTaskIDs == [long.id])
        #expect(capacity.fittingTaskIDs == [quick.id])

        // Acting on the overflow carries it into tomorrow, same as any other
        // carry-over — nothing about "running out of time today" is special-cased.
        try await environment.planning.carryOver(capacity.atRiskTaskIDs, to: today.adding(days: 1), reason: "Ran out of time today")
        let tomorrow = try await environment.planning.tasks(on: today.adding(days: 1))
        #expect(tomorrow.map(\.id) == [long.id])
        #expect(tomorrow.first?.delayReason == "Ran out of time today")
    }

    @Test("A day's own hours and overtime are saved and used for what is left today")
    func perDayWorkingHours() async throws {
        var settings = AppSettings.default
        settings.workdayStartMinutes = 9 * 60
        settings.workdayEndMinutes = 17 * 60
        let (environment, clock, _) = try await makeEnvironment(at: "2026-03-02 16:30", settings: settings)
        let today = clock.today

        let plan = try await environment.planning.setWorkingHours(
            WorkingHours(startMinutes: 10 * 60, endMinutes: 18 * 60, overtimeMinutes: 60),
            for: today
        )
        #expect(plan.capacityMinutes == 9 * 60)
        let stored = try await environment.planning.plan(for: today)
        #expect(stored?.workdayStartMinutes == 10 * 60)
        #expect(stored?.overtimeMinutes == 60)
        #expect(try await environment.planning.workingHours(for: today).latestEndMinutes == 19 * 60)
        #expect(try await environment.planning.remainingCapacityToday().remainingMinutes == 150)
        #expect(try await environment.planning.workload(for: today).workload.capacityMinutes == 9 * 60)

        // Back to the usual hours.
        try await environment.planning.setWorkingHours(nil, for: today)
        #expect(try await environment.planning.plan(for: today)?.hasCustomHours == false)
        #expect(try await environment.planning.remainingCapacityToday().remainingMinutes == 30)
    }

    @Test("Recurring recommendations are approved by the user, then generate occurrences once")
    func recurringLifecycle() async throws {
        let (environment, clock, _) = try await makeEnvironment(at: "2026-03-20 08:00")

        // Three weeks of weekday history.
        for offset in stride(from: -20, through: -1, by: 1) {
            let day = clock.today.adding(days: offset)
            guard !TestSupport.calendar.isWeekend(day: day) else { continue }
            var task = WorkTask(
                title: "Database health check",
                priority: .medium,
                status: .completed,
                plannedDay: day,
                estimatedMinutes: 15,
                createdAt: TestSupport.calendar.date(from: day),
                updatedAt: TestSupport.calendar.date(from: day),
                completedAt: TestSupport.calendar.date(day: day, minutesFromMidnight: 9 * 60)
            )
            task.completionPercent = 100
            try await environment.stack.tasks.save(task)
        }

        let recommendations = try await environment.recurring.recommendations()
        let recommendation = try #require(recommendations.first)
        #expect(recommendation.rule == .weekdays)

        let template = try await environment.recurring.accept(recommendation)
        #expect(template.source == .recommended)

        let generated = try await environment.stack.tasks.tasks(matching: TaskQuery(templateID: template.id))
        #expect(!generated.isEmpty)
        #expect(generated.allSatisfy { $0.plannedDay.map { !TestSupport.calendar.isWeekend(day: $0) } ?? false })
        #expect(generated.allSatisfy { $0.estimatedMinutes == 15 })

        // Running generation again must not duplicate anything.
        let countBefore = generated.count
        _ = try await environment.recurring.generateOccurrences()
        _ = try await environment.recurring.generateOccurrences()
        let after = try await environment.stack.tasks.tasks(matching: TaskQuery(templateID: template.id))
        #expect(after.count == countBefore)

        // And the same pattern is not recommended twice.
        #expect(try await environment.recurring.recommendations().isEmpty)
    }

    @Test("Dismissing a recommendation keeps it from coming back")
    func dismissRecommendation() async throws {
        let (environment, clock, _) = try await makeEnvironment(at: "2026-03-20 08:00")
        for offset in stride(from: -14, through: -1, by: 1) {
            let day = clock.today.adding(days: offset)
            try await environment.stack.tasks.save(
                WorkTask(
                    title: "Morning log review",
                    status: .completed,
                    plannedDay: day,
                    createdAt: TestSupport.calendar.date(from: day),
                    completedAt: TestSupport.calendar.date(from: day)
                )
            )
        }
        let recommendation = try #require(try await environment.recurring.recommendations().first)
        try await environment.recurring.dismiss(recommendation)
        #expect(try await environment.recurring.recommendations().isEmpty)
    }

    @Test("Reminders follow the task and are cancelled when it is finished")
    func reminderPipeline() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Deploy release !critical today at 14:00 ~1h")
        #expect(task.scheduledStartMinutes == 14 * 60)

        var pending = await notifications.pendingIdentifiers()
        #expect(!pending.isEmpty)
        #expect(await environment.reminders.pendingReminders(taskID: task.id).contains { $0.kind == .taskStart })

        // Moving the task re-plans its reminders rather than leaving stale ones.
        _ = try await environment.tasks.reschedule(task.id, to: clock.today.adding(days: 1))
        let afterMove = await notifications.pending.filter { $0.taskID == task.id }
        #expect(afterMove.allSatisfy { $0.fireAt > clock.now })

        _ = try await environment.tasks.start(task.id)
        _ = try await environment.tasks.complete(task.id)
        pending = await notifications.pendingIdentifiers()
        let remaining = notifications.pending.filter { $0.taskID == task.id }
        #expect(remaining.isEmpty)
        #expect(await environment.reminders.pendingReminders(taskID: task.id).isEmpty)
    }

    @Test("Overdue work is reported and notified, but never auto-resolved")
    func overdueMonitoring() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Send compliance report !high today at 09:00 ~30m")
        try await environment.tasks.edit(task.id, TaskPatch(dueAt: TestSupport.date("2026-03-02 10:00")))

        clock.set("2026-03-02 11:00")
        let snapshot = try #require(await environment.overdueMonitor.check())
        #expect(snapshot.overdue.map(\.id) == [task.id])
        #expect(snapshot.needingResolution.map(\.id) == [task.id])

        let stored = try #require(try await environment.stack.tasks.task(id: task.id))
        #expect(stored.status == .planned) // still the user's to resolve
        #expect(notifications.pending.contains { $0.identifier.hasPrefix("overdue-") })
    }

    @Test("Daily review carries unfinished work forward with its reason intact")
    func dailyReview() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let today = clock.today

        let done = try await environment.tasks.quickCapture("Review pull requests today ~45m")
        let slipped = try await environment.tasks.quickCapture("Upgrade staging cluster !high today ~2h")
        _ = try await environment.tasks.start(done.id)
        clock.advance(minutes: 45)
        _ = try await environment.tasks.complete(done.id)

        clock.set("2026-03-02 17:30")
        let review = try await environment.planning.review(for: today)
        #expect(review.completed.map(\.id) == [done.id])
        #expect(review.incomplete.map(\.id) == [slipped.id])
        #expect(review.requiresAttention.map(\.id) == [slipped.id])
        #expect(review.workload.actualMinutes == 45)

        try await environment.planning.saveReview(
            day: today,
            summary: "Cluster upgrade blocked by a vendor ticket.",
            blockers: "Waiting on vendor"
        )
        try await environment.planning.carryOver([slipped.id], to: today.adding(days: 1), reason: "Vendor ticket open")

        let tomorrow = try await environment.planning.tasks(on: today.adding(days: 1))
        #expect(tomorrow.map(\.id) == [slipped.id])
        #expect(tomorrow[0].delayReason == "Vendor ticket open")
        #expect(tomorrow[0].carriedOverCount == 1)

        // Yesterday's record is intact: the completed task is still there.
        let reviewAgain = try await environment.planning.review(for: today)
        #expect(reviewAgain.completed.map(\.id) == [done.id])
        #expect(reviewAgain.plan?.summary == "Cluster upgrade blocked by a vendor ticket.")

        let timeline = try await environment.tasks.timeline(slipped.id)
        #expect(timeline.map(\.kind).contains(.carriedOver))
        #expect(timeline.map(\.kind).contains(.delayRecorded))
    }

    @Test("Sample data can be loaded, reloaded without duplicating, and removed down to nothing")
    func sampleDataLifecycle() async throws {
        let (environment, _, _) = try await makeEnvironment()

        // The user's own work, captured before any sample data exists.
        let own = try await environment.tasks.quickCapture("My real task")

        #expect(!DemoData.isLoaded(in: environment))
        try await DemoData().seed(into: environment)
        #expect(DemoData.isLoaded(in: environment))

        let afterFirstLoad = try await environment.stack.tasks.tasks(matching: TaskQuery(sort: .createdAt))
        let countAfterFirstLoad = afterFirstLoad.count
        #expect(countAfterFirstLoad > 1) // the sample tasks, plus `own`
        #expect(afterFirstLoad.contains { $0.id == own.id }) // untouched

        // Loading again must not double up "Database health check" and co. —
        // it re-seeds instead of piling on top of the previous load.
        try await DemoData().seed(into: environment)
        let afterSecondLoad = try await environment.stack.tasks.count(matching: TaskQuery())
        #expect(afterSecondLoad == countAfterFirstLoad)

        // Sample notes exist (task-attached and standalone) before removal.
        let notesBefore = try await environment.stack.notes.notes(in: Int.min / 2...Int.max / 2)
        #expect(!notesBefore.isEmpty)

        try await DemoData().removeSampleData(from: environment)
        #expect(!DemoData.isLoaded(in: environment))

        // Only the user's own task survives; every sample note is gone too.
        let afterRemoval = try await environment.stack.tasks.tasks(matching: TaskQuery())
        #expect(afterRemoval.map(\.id) == [own.id])
        let notesAfter = try await environment.stack.notes.notes(in: Int.min / 2...Int.max / 2)
        #expect(notesAfter.isEmpty)

        // Removing again when nothing is loaded is a harmless no-op.
        try await DemoData().removeSampleData(from: environment)
    }

    @Test("AttachmentService writes, resolves and deletes the real file alongside its row")
    func attachmentServiceFileLifecycle() async throws {
        let (environment, _, _) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Attach something")

        // `AppEnvironment.inMemory()` already points attachments at a fresh temp
        // directory, so this exercises the exact same path production code does.
        let service = environment.attachments

        let payload = Data("hello world".utf8)
        let attachment = try await service.addData(
            taskID: task.id,
            data: payload,
            displayName: "note.txt",
            kind: .file
        )
        #expect(attachment.byteSize == payload.count)

        let resolvedURL = service.url(for: attachment)
        #expect(FileManager.default.fileExists(atPath: resolvedURL.path))
        #expect(try Data(contentsOf: resolvedURL) == payload)
        #expect(try await service.attachments(taskID: task.id).count == 1)

        // A second attachment, then deleteAll should remove both files and rows.
        _ = try await service.addData(taskID: task.id, data: Data([0x01]), displayName: "b.bin", kind: .file)
        #expect(try await service.attachments(taskID: task.id).count == 2)

        try await service.deleteAll(for: task.id)
        #expect(try await service.attachments(taskID: task.id).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: resolvedURL.path))
    }

    @Test("Deleting a category leaves every task and its history readable")
    func categoryDeletionKeepsHistory() async throws {
        let (environment, _, _) = try await makeEnvironment()
        let category = try await environment.categoriesService.create(
            name: "Vendor work",
            colorHex: "#FF9F0A",
            symbolName: "shippingbox"
        )
        let task = try await environment.tasks.quickCapture("Chase vendor SLA")
        try await environment.tasks.edit(task.id, TaskPatch(categoryID: category.id))
        #expect(try await environment.categoriesService.usageCount(category.id) == 1)

        try await environment.categoriesService.delete(category.id)
        let reloaded = try #require(try await environment.stack.tasks.task(id: task.id))
        #expect(reloaded.categoryID == nil)
        #expect(reloaded.categoryNameSnapshot == "Vendor work")
    }

    @Test("The dashboard reflects the day as it actually stands")
    func dashboard() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let done = try await environment.tasks.quickCapture("Standup today ~15m")
        _ = try await environment.tasks.quickCapture("Refactor billing module today ~3h")
        _ = try await environment.tasks.quickCapture("Idea: evaluate queue library")

        _ = try await environment.tasks.start(done.id)
        clock.advance(minutes: 15)
        _ = try await environment.tasks.complete(done.id)

        let summary = try await environment.analytics.dashboard()
        #expect(summary.plannedToday.count == 2)
        #expect(summary.completedToday == 1)
        #expect(summary.remainingToday == 1)
        #expect(summary.backlogCount == 1)
        #expect(summary.workload.actualMinutes == 15)
        #expect(summary.weekStatistics.completedTasks == 1)
        #expect(!summary.planConfirmed)
    }

    @Test("Settings changes reach the engines and the reminder schedule")
    func settingsPropagate() async throws {
        let (environment, _, notifications) = try await makeEnvironment()
        var settings = environment.settings
        settings.workdayEndMinutes = 13 * 60 // a four-hour day
        settings.notificationsEnabled = false
        try await environment.updateSettings(settings)

        #expect(environment.settings.dailyCapacityMinutes == 240)
        #expect(await notifications.pendingIdentifiers().isEmpty)

        _ = try await environment.tasks.quickCapture("Long task today ~5h")
        let (workload, warnings) = try await environment.planning.workload(for: environment.timeSource.today)
        #expect(workload.capacityMinutes == 240)
        #expect(warnings.contains { $0.kind == .overloaded })
    }
}

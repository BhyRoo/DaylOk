import Foundation
import Testing
@testable import Domain

@Suite("Execution and reminders")
struct ExecutionTests {
    private let calendar = Fixture.calendar()

    @Test("Starting, pausing, resuming and completing records the whole history")
    func lifecycle() throws {
        let lifecycle = TaskLifecycle(calendar: calendar)
        let start = Fixture.date("2026-03-02 09:00", calendar: calendar)
        let task = Fixture.task("Investigate latency", status: .planned)

        let started = try lifecycle.start(task, at: start)
        #expect(started.task.status == .inProgress)
        #expect(started.startsSession)
        #expect(!started.stopsSession)

        let paused = try lifecycle.pause(started.task, at: start.addingTimeInterval(1800), note: "Waiting on logs")
        #expect(paused.task.status == .paused)
        #expect(paused.stopsSession)

        let resumed = try lifecycle.start(paused.task, at: start.addingTimeInterval(3600))
        #expect(resumed.task.status == .inProgress)
        #expect(resumed.startsSession)

        let completed = try lifecycle.complete(resumed.task, at: start.addingTimeInterval(5400))
        #expect(completed.task.status == .completed)
        #expect(completed.task.completionPercent == 100)
        #expect(completed.task.completedAt != nil)
        #expect(completed.stopsSession)

        let kinds = (started.events + paused.events + resumed.events + completed.events).map(\.kind)
        #expect(kinds.contains(.sessionStarted))
        #expect(kinds.contains(.sessionStopped))
        #expect(kinds.filter { $0 == .statusChanged }.count == 4)
    }

    @Test("Illegal transitions are refused")
    func illegalTransitions() {
        let lifecycle = TaskLifecycle(calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar)
        var cancelled = Fixture.task("Dropped")
        cancelled.status = .cancelled

        #expect(throws: DomainError.self) {
            _ = try lifecycle.transition(cancelled, to: .completed, at: now)
        }
        // Reopening completed work is allowed, and explicitly clears completion.
        var done = Fixture.task("Done")
        done.status = .completed
        done.completedAt = now
        let reopened = try? lifecycle.transition(done, to: .inProgress, at: now)
        #expect(reopened?.task.completedAt == nil)
    }

    @Test("Rescheduling preserves history and counts carry-overs")
    func rescheduling() throws {
        let lifecycle = TaskLifecycle(calendar: calendar)
        let now = Fixture.date("2026-03-03 08:30", calendar: calendar)
        let yesterday = calendar.epochDay(for: now).adding(days: -1)
        let task = Fixture.task("Finish report", priority: .high, day: yesterday)

        let moved = try lifecycle.reschedule(
            task,
            to: calendar.epochDay(for: now),
            at: now,
            reason: "Incident took the afternoon",
            isCarryOver: true
        )
        #expect(moved.task.plannedDay == calendar.epochDay(for: now))
        #expect(moved.task.carriedOverCount == 1)
        #expect(moved.task.delayReason == "Incident took the afternoon")
        #expect(moved.events.map(\.kind).contains(.carriedOver))
        #expect(moved.events.map(\.kind).contains(.delayRecorded))
        // The original task value is untouched — nothing is lost.
        #expect(task.plannedDay == yesterday)
        #expect(task.carriedOverCount == 0)
    }

    @Test("Nothing in the domain completes a task on its own")
    func noAutomaticCompletion() {
        let now = Fixture.date("2026-03-02 18:00", calendar: calendar)
        let scheduler = TaskScheduler(
            timeSource: FixedTimeSource(now: now, calendar: calendar),
            settings: .default
        )
        let overdue = Fixture.task(
            "Critical work",
            priority: .critical,
            day: calendar.epochDay(for: now),
            due: Fixture.date("2026-03-02 12:00", calendar: calendar)
        )
        #expect(scheduler.health(of: overdue) == .overdue)
        #expect(overdue.status == .planned) // still open, still the user's call
        #expect(scheduler.requiringResolution([overdue]).count == 1)
    }

    @Test("Sessions accumulate actual time across several stretches of work")
    func multipleSessions() {
        let now = Fixture.date("2026-03-02 17:00", calendar: calendar)
        let taskID = TaskID()
        let sessions = [
            WorkSession(
                taskID: taskID,
                startedAt: Fixture.date("2026-03-02 09:00", calendar: calendar),
                endedAt: Fixture.date("2026-03-02 09:45", calendar: calendar)
            ),
            WorkSession(
                taskID: taskID,
                startedAt: Fixture.date("2026-03-02 14:00", calendar: calendar),
                endedAt: Fixture.date("2026-03-02 14:30", calendar: calendar)
            ),
            // Still running: measured against now.
            WorkSession(taskID: taskID, startedAt: Fixture.date("2026-03-02 16:30", calendar: calendar)),
        ]
        let analyzer = ProductivityAnalyzer(calendar: calendar, settings: .default)
        #expect(analyzer.actualMinutesByTask(sessions: sessions, now: now)[taskID] == 105)
    }

    @Test("Reminder lead times scale with priority")
    func reminderLeadTimes() {
        let policy = ReminderPolicy(settings: .default, calendar: calendar)
        let now = Fixture.date("2026-03-02 08:00", calendar: calendar)
        let due = Fixture.date("2026-03-02 16:00", calendar: calendar)

        let critical = policy.reminders(
            for: Fixture.task("Critical", priority: .critical, day: calendar.epochDay(for: now), due: due),
            now: now
        )
        let low = policy.reminders(
            for: Fixture.task("Low", priority: .low, day: calendar.epochDay(for: now), due: due),
            now: now
        )

        #expect(critical.contains { $0.kind == .beforeDeadline })
        #expect(critical.contains { $0.kind == .overdue })
        // Low priority gets a deadline nudge but no overdue chase.
        #expect(low.contains { $0.kind == .beforeDeadline })
        #expect(!low.contains { $0.kind == .overdue })

        let criticalLead = critical.first { $0.kind == .beforeDeadline }?.fireAt ?? .distantPast
        let lowLead = low.first { $0.kind == .beforeDeadline }?.fireAt ?? .distantPast
        #expect(criticalLead < lowLead) // critical is warned earlier
    }

    @Test("Reminders are never scheduled in the past, and respect the settings switches")
    func reminderGuards() {
        let now = Fixture.date("2026-03-02 12:00", calendar: calendar)
        let past = Fixture.date("2026-03-02 09:00", calendar: calendar)
        let policy = ReminderPolicy(settings: .default, calendar: calendar)
        let overdue = Fixture.task("Already late", day: calendar.epochDay(for: now), due: past)
        #expect(policy.reminders(for: overdue, now: now).isEmpty)

        var silent = AppSettings.default
        silent.notificationsEnabled = false
        let silentPolicy = ReminderPolicy(settings: silent, calendar: calendar)
        let future = Fixture.task(
            "Later",
            day: calendar.epochDay(for: now),
            due: Fixture.date("2026-03-02 16:00", calendar: calendar)
        )
        #expect(silentPolicy.reminders(for: future, now: now).isEmpty)
        #expect(silentPolicy.routineReminders(from: now).isEmpty)
    }

    @Test("Routine reminders only land on configured working days")
    func routineReminders() {
        var settings = AppSettings.default
        settings.workingWeekdays = [.monday, .tuesday, .wednesday, .thursday, .friday]
        let policy = ReminderPolicy(settings: settings, calendar: calendar)
        let now = Fixture.date("2026-03-02 06:00", calendar: calendar) // Monday
        let reminders = policy.routineReminders(from: now, days: 7)

        // 5 working days × (planning + 2 repeats, review)
        #expect(reminders.count == 20)
        #expect(reminders.allSatisfy { !calendar.isDateInWeekend($0.fireAt) })
        #expect(reminders.allSatisfy { $0.fireAt > now })
    }

    @Test("The daily review separates completed, incomplete and delayed work")
    func dailyReview() {
        let now = Fixture.date("2026-03-02 17:30", calendar: calendar)
        let day = calendar.epochDay(for: now)
        let builder = DailyReviewBuilder(settings: .default, calendar: calendar)

        var completed = Fixture.task("Shipped", day: day, estimate: 60)
        completed.status = .completed
        completed.completedAt = Fixture.date("2026-03-02 11:00", calendar: calendar)

        var carried = Fixture.task("Still open", priority: .high, day: day, estimate: 120)
        carried.carriedOverCount = 1

        let review = builder.build(
            day: day,
            tasks: [completed, carried],
            sessions: [
                WorkSession(
                    taskID: completed.id,
                    startedAt: Fixture.date("2026-03-02 10:00", calendar: calendar),
                    endedAt: Fixture.date("2026-03-02 11:00", calendar: calendar)
                ),
            ],
            notes: [Note(day: day, kind: .blocker, body: "Waiting on vendor")],
            plan: DailyPlan(day: day, capacityMinutes: 480),
            now: now
        )

        #expect(review.completed.count == 1)
        #expect(review.incomplete.count == 1)
        #expect(review.delayed.count == 1)
        #expect(review.requiresAttention.count == 1)
        #expect(review.workload.plannedMinutes == 180)
        #expect(review.workload.actualMinutes == 60)
        #expect(abs(review.completionRate - 0.5) < 0.001)
        #expect(review.notes.count == 1)
    }
}

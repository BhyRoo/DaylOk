import Foundation
import Testing
@testable import Domain

@Suite("Schedule conflicts and deadline risk")
struct WorkloadWarningTests {
    private let calendar = Fixture.calendar()

    private func warnings(_ tasks: [WorkTask], now: String) -> [PlanWarning] {
        let planner = WorkloadPlanner(settings: .default, calendar: calendar)
        let day = Fixture.day("2026-03-02", calendar: calendar)
        let now = Fixture.date(now, calendar: calendar)
        let workload = planner.workload(day: day, tasks: tasks, sessions: [], now: now)
        return planner.warnings(day: day, tasks: tasks, workload: workload, now: now)
    }

    @Test("A long block conflicts with a later task even when a short one sits between them")
    func threeWayConflict() {
        let day = Fixture.day("2026-03-02", calendar: calendar)
        let a = Fixture.task("A", day: day, start: 9 * 60, estimate: 180)        // 09:00–12:00
        let b = Fixture.task("B", day: day, start: 9 * 60 + 30, estimate: 30)    // 09:30–10:00
        let c = Fixture.task("C", day: day, start: 11 * 60, estimate: 30)        // 11:00–11:30

        let pairs = warnings([a, b, c], now: "2026-03-02 08:00")
            .filter { $0.kind == .scheduleConflict }
            .map { Set($0.taskIDs) }
        #expect(pairs.contains([a.id, b.id]))
        #expect(pairs.contains([a.id, c.id]))
        #expect(!pairs.contains([b.id, c.id]))
        #expect(pairs.count == 2)
    }

    @Test("Back-to-back slots are not a conflict")
    func adjacentSlots() {
        let day = Fixture.day("2026-03-02", calendar: calendar)
        let tasks = [
            Fixture.task("A", day: day, start: 9 * 60, estimate: 60),
            Fixture.task("B", day: day, start: 10 * 60, estimate: 60),
        ]
        #expect(!warnings(tasks, now: "2026-03-02 08:00").contains { $0.kind == .scheduleConflict })
    }

    @Test("Deadline risk adds up the work due by each deadline")
    func cumulativeDeadlineRisk() {
        let day = Fixture.day("2026-03-02", calendar: calendar)
        let noon = Fixture.date("2026-03-02 12:00", calendar: calendar)
        let evening = Fixture.date("2026-03-02 17:00", calendar: calendar)
        // 3 hours until noon: each 2-hour task fits alone, but not both.
        let first = Fixture.task("First", day: day, due: noon, estimate: 120)
        let second = Fixture.task("Second", day: day, due: noon, estimate: 120)
        // 8 hours until 17:00 covers all 5 hours of work.
        let later = Fixture.task("Later", day: day, due: evening, estimate: 60)

        let risk = warnings([first, second, later], now: "2026-03-02 09:00")
            .first { $0.kind == .deadlineAtRisk }
        #expect(Set(risk?.taskIDs ?? []) == [first.id, second.id])
    }

    @Test("Earlier deadlines eat into the time before later ones")
    func earlierWorkCountsAgainstLaterDeadlines() {
        let day = Fixture.day("2026-03-02", calendar: calendar)
        let first = Fixture.task("First", day: day, due: Fixture.date("2026-03-02 11:00", calendar: calendar), estimate: 120)
        let second = Fixture.task("Second", day: day, due: Fixture.date("2026-03-02 12:00", calendar: calendar), estimate: 120)
        let risk = warnings([first, second], now: "2026-03-02 09:00").first { $0.kind == .deadlineAtRisk }
        #expect(risk?.taskIDs == [second.id])
    }
}

@Suite("Lifecycle invariants")
struct LifecycleInvariantTests {
    private let calendar = Fixture.calendar()
    private var lifecycle: TaskLifecycle { TaskLifecycle(calendar: calendar) }
    private var now: Date { Fixture.date("2026-03-03 10:00", calendar: calendar) }

    @Test("Moving to the Backlog takes the task off its day and time")
    func backlogClearsDay() throws {
        var task = Fixture.task("Planned", day: Fixture.day("2026-03-05", calendar: calendar), start: 600)
        task.status = .planned
        let moved = try lifecycle.transition(task, to: .backlog, at: now)
        #expect(moved.task.plannedDay == nil)
        #expect(moved.task.scheduledStartMinutes == nil)

        var cancelled = Fixture.task("Dropped", day: Fixture.day("2026-03-05", calendar: calendar))
        cancelled.status = .cancelled
        #expect(try lifecycle.transition(cancelled, to: .backlog, at: now).task.plannedDay == nil)
    }

    @Test("A planned task always has a day")
    func plannedHasDay() throws {
        let backlog = Fixture.task("Idea", status: .backlog)
        let planned = try lifecycle.transition(backlog, to: .planned, at: now)
        #expect(planned.task.plannedDay == calendar.epochDay(for: now))

        var cancelled = Fixture.task("Dropped", day: nil)
        cancelled.status = .cancelled
        #expect(try lifecycle.transition(cancelled, to: .planned, at: now).task.plannedDay != nil)
    }

    @Test("Reopening completed work resets its progress")
    func reopenResetsProgress() throws {
        let started = try lifecycle.start(Fixture.task("Done", day: calendar.epochDay(for: now)), at: now)
        let done = try lifecycle.complete(started.task, at: now)
        #expect(done.task.completionPercent == 100)
        #expect(try lifecycle.transition(done.task, to: .planned, at: now).task.completionPercent == 0)
        #expect(try lifecycle.transition(done.task, to: .inProgress, at: now).task.completionPercent == 0)
    }

    @Test("A task is started before it can be completed; paused work can be completed")
    func completeNeedsStart() throws {
        let planned = Fixture.task("Write report", day: calendar.epochDay(for: now))
        #expect(throws: DomainError.self) { try lifecycle.complete(planned, at: now) }
        var backlog = planned
        backlog.status = .backlog
        #expect(throws: DomainError.self) { try lifecycle.complete(backlog, at: now) }

        let running = try lifecycle.start(planned, at: now).task
        let paused = try lifecycle.pause(running, at: now).task
        #expect(try lifecycle.complete(paused, at: now).task.status == .completed)
        #expect(try lifecycle.complete(running, at: now).task.status == .completed)
    }

    @Test("Pausing keeps the progress made so far")
    func pauseKeepsProgress() throws {
        var task = Fixture.task("Work", day: calendar.epochDay(for: now))
        task.status = .inProgress
        task.completionPercent = 40
        #expect(try lifecycle.pause(task, at: now).task.completionPercent == 40)
    }

    @Test("Closed tasks cannot be rescheduled")
    func rescheduleOnlyOpen() throws {
        let tomorrow = calendar.epochDay(for: now).adding(days: 1)
        for status in [TaskStatus.completed, .cancelled] {
            var task = Fixture.task("Closed", day: calendar.epochDay(for: now))
            task.status = status
            #expect(throws: DomainError.self) {
                _ = try lifecycle.reschedule(task, to: tomorrow, at: now)
            }
        }
    }

    @Test("Rescheduling an Backlog task plans it through the state machine")
    func rescheduleBacklogRecordsTransition() throws {
        let tomorrow = calendar.epochDay(for: now).adding(days: 1)
        let moved = try lifecycle.reschedule(Fixture.task("Idea", status: .backlog), to: tomorrow, at: now)
        #expect(moved.task.status == .planned)
        #expect(moved.task.plannedDay == tomorrow)
        let statusChange = moved.events.first { $0.kind == .statusChanged }
        #expect(statusChange?.fromStatus == .backlog)
        #expect(statusChange?.toStatus == .planned)
        #expect(moved.events.contains { $0.kind == .rescheduled })
    }

    @Test("Rescheduling running work keeps it running")
    func rescheduleKeepsStatus() throws {
        var task = Fixture.task("Running", day: calendar.epochDay(for: now))
        task.status = .inProgress
        let moved = try lifecycle.reschedule(task, to: calendar.epochDay(for: now).adding(days: 1), at: now)
        #expect(moved.task.status == .inProgress)
        #expect(!moved.events.contains { $0.kind == .statusChanged })
    }
}

@Suite("Today plan buckets")
struct TodayPlanBucketTests {
    private let calendar = Fixture.calendar()

    @Test("High-priority work already planned for a later day stays out of today's proposal")
    func futureHighPriorityStaysPut() {
        let now = Fixture.date("2026-03-03 08:30", calendar: calendar)
        let today = calendar.epochDay(for: now)
        let builder = TodayPlanBuilder(settings: .default, calendar: calendar)

        let unplanned = Fixture.task("Unplanned critical", priority: .critical, status: .backlog)
        let future = Fixture.task("Friday critical", priority: .critical, day: today.adding(days: 3))
        var recurring = Fixture.task("Critical recurring", priority: .critical, day: today)
        recurring.templateID = TemplateID()

        let proposal = builder.build(day: today, openTasks: [unplanned, future, recurring], recommendations: [], now: now)
        #expect(proposal.highPriority.map(\.title) == ["Unplanned critical"])
        #expect(proposal.recurringDue.map(\.title) == ["Critical recurring"])
        #expect(proposal.suggestionCount == 2)
    }
}

@Suite("Keyword categories")
struct KeywordCategoryTests {
    private let calendar = Fixture.calendar()

    private func category(for input: String) -> String? {
        let categories = TaskCategory.defaults()
        let engine = TaskSuggestionEngine(settings: .default, calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar)
        let suggestion = engine.suggest(input: input, history: [], categories: categories, now: now)
        return categories.first { $0.id == suggestion.categoryID }?.name
    }

    @Test("Keywords match whole words, not fragments inside other words")
    func wholeWordsOnly() {
        // "ci" in "specific", "call" in "recall", "sop" in "isopropyl".
        #expect(category(for: "Recall specific isopropyl order") == nil)
        #expect(category(for: "Fix the CI pipeline") == "DevOps")
        #expect(category(for: "Call with vendor") == "Meeting")
    }

    @Test("Multi-word and punctuated keywords and simple plurals still match")
    func phrases() {
        #expect(category(for: "Database health check") == "Infrastructure")
        #expect(category(for: "Weekly health check") == "Monitoring")
        #expect(category(for: "Morning stand-up") == "Meeting")
        #expect(category(for: "1:1 with Sam") == "Meeting")
        #expect(category(for: "Tune alerts") == "Monitoring")
        // "health" and "check" alone, out of order, are not the phrase.
        #expect(category(for: "Check team health") == nil)
    }
}

@Suite("Per-priority rules")
struct PriorityRuleTests {
    @Test("Reminder leads come from the priority's own values")
    func reminderLeads() {
        var settings = AppSettings.default
        settings.deadlineLeadMinutes = 60
        let policy = ReminderPolicy(settings: settings, calendar: Fixture.calendar())
        #expect(policy.deadlineLead(for: .low) == 30 * 60)
        #expect(policy.deadlineLead(for: .medium) == 60 * 60)
        #expect(policy.deadlineLead(for: .high) == 120 * 60)
        #expect(policy.deadlineLead(for: .critical) == 240 * 60)
        #expect(policy.startLead(for: .medium) == 0)
        #expect(policy.startLead(for: .critical) == 10 * 60)
    }

    @Test("Every per-priority value grows with priority")
    func monotonic() {
        let ordered = Priority.allCases.sorted()
        for (lower, higher) in zip(ordered, ordered.dropFirst()) {
            #expect(lower.schedulingWeight < higher.schedulingWeight)
            #expect(lower.deadlineLeadMultiplier < higher.deadlineLeadMultiplier)
            #expect(lower.startLeadMinutes <= higher.startLeadMinutes)
        }
        #expect(!Priority.low.remindsWhenOverdue && Priority.medium.remindsWhenOverdue)
        #expect(Priority.critical.remindsAtWorkdayStart && !Priority.high.remindsAtWorkdayStart)
    }
}

@Suite("Quick capture grammar")
struct QuickCaptureGrammarTests {
    private let calendar = Fixture.calendar()
    private var parser: NaturalInputParser { NaturalInputParser(calendar: calendar) }
    private var now: Date { Fixture.date("2026-03-02 09:00", calendar: calendar) } // Monday
    private var today: EpochDay { calendar.epochDay(for: now) }

    @Test("A weekday inside the title stays in the title")
    func weekdayInsideTitle() {
        let parsed = parser.parse("Prepare monday meeting notes", now: now)
        #expect(parsed.title == "Prepare monday meeting notes")
        #expect(parsed.plannedDay == nil)

        let withHints = parser.parse("Review friday release !high ~30m", now: now)
        #expect(withHints.title == "Review friday release")
        #expect(withHints.plannedDay == nil)
        #expect(withHints.priority == .high)
        #expect(withHints.estimateMinutes == 30)
    }

    @Test("A weekday at the end of the line plans the task")
    func trailingWeekday() {
        let parsed = parser.parse("Retro friday", now: now)
        #expect(parsed.title == "Retro")
        #expect(parsed.plannedDay == today.adding(days: 4))

        let withTime = parser.parse("Team sync wednesday at 10:00 ~30m", now: now)
        #expect(withTime.title == "Team sync")
        #expect(withTime.plannedDay == today.adding(days: 2))
        #expect(withTime.startMinutes == 600)

        let next = parser.parse("Plan next friday offsite", now: now)
        #expect(next.plannedDay == today.adding(days: 11))
        #expect(next.title == "Plan offsite")
    }

    @Test("Twelve-hour times reject hours outside 1–12")
    func twelveHourClock() {
        #expect(parser.parse("Call at 3pm", now: now).startMinutes == 15 * 60)
        #expect(parser.parse("Call at 12pm", now: now).startMinutes == 12 * 60)
        #expect(parser.parse("Call at 12am", now: now).startMinutes == 0)
        #expect(parser.parse("Call at 9:30am", now: now).startMinutes == 9 * 60 + 30)

        let invalid = parser.parse("Call at 13pm", now: now)
        #expect(invalid.startMinutes == nil)
        #expect(invalid.title == "Call at 13pm")
        #expect(parser.parse("Call at 0am", now: now).startMinutes == nil)
        #expect(parser.parse("Call at 24:00", now: now).startMinutes == nil)
        #expect(parser.parse("Call @14:15", now: now).startMinutes == 14 * 60 + 15)
    }

    @Test("Category hints keep the case the user typed")
    func categoryCase() {
        let parsed = parser.parse("Rotate keys #DevOps", now: now)
        #expect(parsed.title == "Rotate keys")
        #expect(parsed.categoryHint == "DevOps")
    }

    @Test("A deadline without a planned day plans the task for the deadline day")
    func deadlinePlansDay() {
        let parsed = parser.parse("Submit report due tomorrow at 10:00 ~1h", now: now)
        #expect(parsed.plannedDay == today.adding(days: 1))
        #expect(parsed.dueDate == calendar.date(day: today.adding(days: 1), minutesFromMidnight: 11 * 60))
    }

    @Test("Custom recognizers extend the grammar")
    func customRecognizer() {
        struct Urgent: TokenRecognizer {
            func recognize(_ tokens: ArraySlice<QuickInputToken>, context: QuickInputContext, into draft: inout QuickInputDraft) -> TokenMatch? {
                guard tokens.first?.lower == "urgent" else { return nil }
                draft.result.priority = .critical
                return TokenMatch(consumed: 1)
            }
        }
        let custom = NaturalInputParser(calendar: calendar, recognizers: [Urgent()] + NaturalInputParser.defaultRecognizers)
        let parsed = custom.parse("urgent Restart cluster", now: now)
        #expect(parsed.priority == .critical)
        #expect(parsed.title == "Restart cluster")
    }
}

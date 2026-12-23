import Foundation
import Testing
@testable import Domain
@testable import Services

@Suite("Checklists, habits, projects and search")
struct PersonalWorkflowTests {
    private func makeWorld() async throws -> (AppEnvironment, MutableClock, RecordingNotificationService) {
        let clock = MutableClock(now: TestSupport.date("2026-03-02 08:00"), calendar: TestSupport.calendar)
        let notifications = RecordingNotificationService()
        return (try await AppEnvironment.inMemory(timeSource: clock, notifications: notifications), clock, notifications)
    }

    @Test("Progress follows the steps, and stays where it was once they are gone")
    func checklist() async throws {
        let (environment, _, _) = try await makeWorld()
        let task = try await environment.tasks.quickCapture("Release today")
        let lists = environment.checklists
        try await lists.add("Build\n\n Test \nShip\nTell", to: task.id)
        var items = try await lists.items(for: task.id)
        #expect(items.map(\.title) == ["Build", "Test", "Ship", "Tell"])
        try await lists.setDone(true, item: items[0])
        #expect(try await environment.queries.task(id: task.id)?.completionPercent == 25)

        try await lists.move(items[3].id, to: items[0].id, in: task.id)
        #expect(try await lists.items(for: task.id).map(\.title) == ["Tell", "Build", "Test", "Ship"])
        try await lists.rename(items[1], to: "  ")
        try await lists.delete(items[2])
        #expect(try await environment.queries.task(id: task.id)?.completionPercent == 50)

        // Finished step first: the open one left means 0 %, and that stays.
        for item in try await lists.items(for: task.id).reversed() { try await lists.delete(item) }
        #expect(try await environment.queries.task(id: task.id)?.completionPercent == 0)

        try await lists.add("Again", to: task.id)
        _ = try await environment.tasks.start(task.id)
        _ = try await environment.tasks.complete(task.id)
        items = try await lists.items(for: task.id)
        await #expect(throws: DomainError.self) { try await lists.setDone(true, item: items[0]) }
        // Steps go with a task deleted for good.
        try await environment.tasks.delete(task.id)
        #expect(try await lists.items(for: task.id).isEmpty)
    }

    @Test("Habits are checked per day and never in the future")
    func habits() async throws {
        let (environment, clock, _) = try await makeWorld()
        let habit = Habit(title: " Read ", startDay: clock.today)
        try await environment.habits.save(habit)
        try await environment.habits.setChecked(true, habit.id, on: clock.today)
        try await environment.habits.setChecked(true, habit.id, on: clock.today)
        try await environment.habits.setChecked(true, habit.id, on: clock.today.adding(days: -1))
        var progress = try #require(try await environment.habits.progress().first)
        #expect(progress.habit.title == "Read")
        #expect(progress.statistics.currentStreak == 2)
        try await environment.habits.setChecked(false, habit.id, on: clock.today)
        progress = try #require(try await environment.habits.progress().first)
        #expect(!progress.statistics.isDoneToday && progress.statistics.currentStreak == 1)
        await #expect(throws: DomainError.self) {
            try await environment.habits.setChecked(true, habit.id, on: clock.today.adding(days: 1))
        }
        try await environment.habits.setArchived(true, progress.habit)
        #expect(try await environment.habits.progress().isEmpty)
        #expect(try await environment.habits.progress(includeArchived: true).first?.checkedDays.count == 1)
    }

    @Test("Deleting a project keeps its tasks")
    func projects() async throws {
        let (environment, _, _) = try await makeWorld()
        let project = Project(title: "Launch", createdAt: Date())
        try await environment.projects.save(project)
        let task = try await environment.tasks.quickCapture("Write the page ~45m")
        try await environment.tasks.edit(task.id, TaskPatch(projectID: .some(project.id)))
        let overview = try #require(try await environment.projects.overviews().first)
        #expect(overview.progress.total == 1 && overview.progress.remainingMinutes == 45)
        // Editing something else keeps the project.
        try await environment.tasks.edit(task.id, TaskPatch(points: .some(3)))
        #expect(try await environment.projects.tasks(in: project.id).map(\.id) == [task.id])
        try await environment.projects.delete(project.id)
        let kept = try #require(try await environment.queries.task(id: task.id))
        #expect(kept.projectID == nil)
    }

    @Test("Search finds titles, details and notes, open work first, never the Trash")
    func search() async throws {
        let (environment, _, _) = try await makeWorld()
        let done = try await environment.tasks.quickCapture("Invoice March today")
        _ = try await environment.tasks.start(done.id)
        _ = try await environment.tasks.complete(done.id)
        let open = try await environment.tasks.quickCapture("Send invoice April")
        let noted = try await environment.tasks.quickCapture("Call the bank")
        try await environment.tasks.addProgressNote(noted.id, body: "They asked for the INVOICE number")
        let trashed = try await environment.tasks.quickCapture("Invoice old")
        _ = try await environment.tasks.moveToTrash(trashed.id)
        let results = try await environment.search("invoice")
        #expect(results.tasks.map(\.id) == [open.id, done.id])
        #expect(results.notes.map(\.task.id) == [noted.id])
        #expect(try await environment.search("  ").isEmpty)
        #expect(try await environment.search("100%").isEmpty)
    }

    @Test("Actual time of similar finished work is suggested")
    func actualEstimate() async throws {
        let (environment, clock, _) = try await makeWorld()
        for minutes in [80, 90] {
            let task = try await environment.tasks.quickCapture("Weekly report today ~30m")
            _ = try await environment.tasks.start(task.id)
            clock.advance(minutes: minutes)
            _ = try await environment.tasks.complete(task.id)
        }
        // The logged time wins over the 30 minutes that were estimated…
        #expect(try await environment.tasks.suggestion(for: "Weekly report").estimateMinutes == 85)
        // …but never over what the user typed; the difference is only pointed out.
        let typed = try await environment.tasks.suggestion(for: "Weekly report ~20m")
        #expect(typed.estimateMinutes == 20 && typed.actualEstimate?.differs(from: 20) == true)
        #expect(try await environment.tasks.suggestion(for: "Something else").actualEstimate == nil)
    }

    @Test("The weekly review looks back from Monday and ahead from Friday")
    func weeklyReview() async throws {
        let (environment, clock, _) = try await makeWorld()
        let first = clock.today
        let task = try await environment.tasks.quickCapture("Plan today")
        try await environment.tasks.edit(task.id, TaskPatch(points: .some(5)))
        _ = try await environment.tasks.start(task.id)
        clock.advance(minutes: 30)
        _ = try await environment.tasks.complete(task.id)
        let left = try await environment.tasks.quickCapture("Leftover today")

        clock.set("2026-03-06 15:00")
        var review = try await environment.insights.weeklyReview()
        #expect(review.lastWeek.lowerBound == first)
        #expect(review.nextWeek.lowerBound == first.adding(days: 7))
        #expect(review.completedPoints == 5 && review.statistics.actualMinutes == 30)
        #expect(review.leftovers.map(\.id) == [left.id])
        clock.set("2026-03-09 09:00")
        review = try await environment.insights.weeklyReview()
        #expect(review.lastWeek.lowerBound == first && review.leftovers.map(\.id) == [left.id])
    }

    @Test("Focus notifications survive a rebuild and end with the session")
    func focus() async throws {
        let (environment, clock, notifications) = try await makeWorld()
        let session = FocusSession(taskID: TaskID(), title: "t", startedAt: clock.now, focusMinutes: 25, breakMinutes: 5)
        await environment.reminders.scheduleFocus(session)
        await environment.reminders.rebuildAll()
        #expect(notifications.pending.filter { $0.identifier.hasPrefix("focus-") }.map(\.fireAt) == [session.focusEnds, session.breakEnds])
        await environment.reminders.scheduleFocus(nil)
        #expect(!notifications.pending.contains { $0.identifier.hasPrefix("focus-") })
    }
}

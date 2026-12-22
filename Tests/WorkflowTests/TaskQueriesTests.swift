import Foundation
import Testing
@testable import Domain
@testable import Services

/// The read-only queries the UI uses instead of touching the database stack.
@Suite("Task queries")
struct TaskQueriesTests {
    private func makeEnvironment() async throws -> (AppEnvironment, MutableClock) {
        let clock = MutableClock(now: TestSupport.date("2026-03-02 08:30"), calendar: TestSupport.calendar)
        let environment = try await AppEnvironment.inMemory(timeSource: clock)
        return (environment, clock)
    }

    @Test("task(id:) finds a task and returns nil once it is deleted")
    func taskByID() async throws {
        let (environment, _) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Write the quarterly report")
        #expect(try await environment.queries.task(id: task.id)?.title == "Write the quarterly report")
        try await environment.tasks.delete(task.id)
        #expect(try await environment.queries.task(id: task.id) == nil)
    }

    @Test("backlog() lists unplanned work and honours search and priority filters")
    func backlogFilters() async throws {
        let (environment, clock) = try await makeEnvironment()
        let report = try await environment.tasks.quickCapture("Write the quarterly report")
        let outage = try await environment.tasks.quickCapture("Investigate the outage !critical")
        let planned = try await environment.tasks.quickCapture("Review pull requests")
        _ = try await environment.planning.addToPlan(planned.id, day: clock.today)

        let all = try await environment.queries.backlog()
        #expect(Set(all.map(\.id)) == [report.id, outage.id])

        let searched = try await environment.queries.backlog(searchText: "  quarterly ")
        #expect(searched.map(\.id) == [report.id])

        let critical = try await environment.queries.backlog(priorities: [.critical])
        #expect(critical.map(\.id) == [outage.id])
    }

    @Test("upcoming() groups open work by planned day within the horizon")
    func upcomingGroups() async throws {
        let (environment, clock) = try await makeEnvironment()
        let today = clock.today
        let first = try await environment.tasks.quickCapture("Prepare slides")
        let second = try await environment.tasks.quickCapture("Book travel")
        let far = try await environment.tasks.quickCapture("Renew certificate")
        _ = try await environment.planning.addToPlan(first.id, day: today.adding(days: 2))
        _ = try await environment.planning.addToPlan(second.id, day: today)
        _ = try await environment.planning.addToPlan(far.id, day: today.adding(days: 30))

        let groups = try await environment.queries.upcoming(from: today, horizonDays: 7)
        #expect(groups.map(\.day) == [today, today.adding(days: 2)])
        #expect(groups.map { $0.tasks.map(\.id) } == [[second.id], [first.id]])
    }

    @Test("unscheduledWithDeadline() only returns backlog tasks that carry a deadline")
    func deadlinesWithoutDay() async throws {
        let (environment, clock) = try await makeEnvironment()
        var withDeadline = try await environment.tasks.quickCapture("File taxes")
        withDeadline.dueAt = clock.now.addingTimeInterval(3 * 86_400)
        try await environment.tasks.update(withDeadline)
        _ = try await environment.tasks.quickCapture("Someday: learn Rust")

        let result = try await environment.queries.unscheduledWithDeadline()
        #expect(result.map(\.id) == [withDeadline.id])
    }

    @Test("sidebarCounts() counts backlog, today and upcoming work")
    func sidebarCounts() async throws {
        let (environment, clock) = try await makeEnvironment()
        _ = try await environment.tasks.quickCapture("Backlog item")
        let todayTask = try await environment.tasks.quickCapture("Today item")
        let laterTask = try await environment.tasks.quickCapture("Later item")
        _ = try await environment.planning.addToPlan(todayTask.id, day: clock.today)
        _ = try await environment.planning.addToPlan(laterTask.id, day: clock.today.adding(days: 3))

        let counts = try await environment.queries.sidebarCounts(today: clock.today)
        #expect(counts.backlog == 1)
        #expect(counts.today == 1)
        #expect(counts.upcoming == 1)
        #expect(counts.overdue == 0)
    }

    @Test("occurrenceCounts() reports zero for a template with no generated tasks")
    func occurrenceCountsEmpty() async throws {
        let (environment, _) = try await makeEnvironment()
        let id = TemplateID()
        let counts = try await environment.queries.occurrenceCounts(for: [id])
        #expect(counts == [id: 0])
    }
}

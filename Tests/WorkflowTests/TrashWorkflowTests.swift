import Foundation
import Testing
@testable import Domain
@testable import Persistence
@testable import Services

@Suite("Trash")
struct TrashWorkflowTests {
    private func makeEnvironment(
        at date: String = "2026-03-02 08:30"
    ) async throws -> (environment: AppEnvironment, clock: MutableClock, notifications: RecordingNotificationService) {
        let clock = MutableClock(now: TestSupport.date(date), calendar: TestSupport.calendar)
        let notifications = RecordingNotificationService()
        let environment = try await AppEnvironment.inMemory(timeSource: clock, notifications: notifications)
        return (environment, clock, notifications)
    }

    @Test("Deleting moves a task to the Trash: hidden everywhere, history and data kept")
    func moveToTrashHidesTask() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Rotate TLS certificates today at 10:00 !high")
        let backlogTask = try await environment.tasks.quickCapture("Read RFC 9110")
        try await environment.tasks.addProgressNote(task.id, body: "Staging done")
        #expect(notifications.pending.contains { $0.taskID == task.id })

        let trashed = try await environment.tasks.moveToTrash(task.id)
        _ = try await environment.tasks.moveToTrash(backlogTask.id)

        #expect(trashed.isTrashed)
        #expect(trashed.status == task.status)
        #expect(try await environment.planning.tasks(on: clock.today).isEmpty)
        #expect(try await environment.stack.tasks.tasks(matching: .backlog()).isEmpty)
        #expect(try await environment.stack.tasks.tasks(matching: .open()).isEmpty)
        #expect(try await environment.stack.tasks.tasks(matching: TaskQuery(searchText: "TLS")).isEmpty)
        let counts = try await environment.queries.sidebarCounts(today: clock.today)
        #expect(counts.today == 0 && counts.backlog == 0 && counts.trash == 2)
        #expect(!notifications.pending.contains { $0.taskID == task.id })

        // Nothing is lost: the Trash holds the task, its notes and its timeline.
        #expect(try await environment.tasks.trashedTasks().map(\.id).sorted { $0.rawValue < $1.rawValue }
            == [task.id, backlogTask.id].sorted { $0.rawValue < $1.rawValue })
        #expect(try await environment.tasks.notes(for: task.id).count == 1)
        #expect(try await environment.tasks.timeline(task.id).map(\.kind).contains(.movedToTrash))
    }

    @Test("Restoring brings a task back exactly where it was, reminders included")
    func restoreBringsTaskBack() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Rotate TLS certificates today at 10:00 !high")
        _ = try await environment.tasks.moveToTrash(task.id)

        let restored = try await environment.tasks.restoreFromTrash(task.id)

        #expect(!restored.isTrashed)
        #expect(restored.plannedDay == task.plannedDay)
        #expect(try await environment.planning.tasks(on: clock.today).map(\.id) == [task.id])
        #expect(try await environment.tasks.trashedTasks().isEmpty)
        #expect(notifications.pending.contains { $0.taskID == task.id })
        #expect(try await environment.tasks.timeline(task.id).map(\.kind).contains(.restoredFromTrash))
    }

    @Test("A running task is paused and its session closed when it goes to the Trash")
    func trashingStopsRunningTask() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Investigate slow query today")
        _ = try await environment.tasks.start(task.id)
        clock.advance(minutes: 25)

        let trashed = try await environment.tasks.moveToTrash(task.id)

        #expect(trashed.status == .paused)
        #expect(try await environment.tasks.runningTasks().isEmpty)
        let sessions = try await environment.tasks.sessions(for: task.id)
        #expect(sessions.count == 1 && sessions[0].endedAt != nil)

        // It comes back paused, ready to resume.
        #expect(try await environment.tasks.restoreFromTrash(task.id).status == .paused)
    }

    @Test("A task in the Trash cannot be started, edited or planned until restored")
    func trashedTaskIsReadOnly() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Draft quarterly report")
        _ = try await environment.tasks.moveToTrash(task.id)

        await #expect(throws: DomainError.self) { try await environment.tasks.start(task.id) }
        await #expect(throws: DomainError.self) {
            try await environment.tasks.edit(task.id, TaskPatch(title: "Changed"))
        }
        await #expect(throws: DomainError.self) {
            try await environment.tasks.moveToTrash(task.id)
        }
        await #expect(throws: DomainError.self) {
            try await environment.planning.addToPlan(task.id, day: clock.today)
        }
        #expect(try await environment.queries.task(id: task.id)?.title == "Draft quarterly report")
    }

    @Test("Emptying the Trash deletes permanently; live tasks are untouched")
    func emptyTrashDeletesPermanently() async throws {
        let (environment, _, _) = try await makeEnvironment()
        let keep = try await environment.tasks.quickCapture("Keep me")
        let first = try await environment.tasks.quickCapture("Throw away one")
        let second = try await environment.tasks.quickCapture("Throw away two")
        _ = try await environment.tasks.moveToTrash(first.id)
        _ = try await environment.tasks.moveToTrash(second.id)

        #expect(try await environment.tasks.emptyTrash() == 2)

        #expect(try await environment.queries.task(id: first.id) == nil)
        #expect(try await environment.queries.task(id: second.id) == nil)
        #expect(try await environment.queries.task(id: keep.id) != nil)
        #expect(try await environment.tasks.trashedTasks().isEmpty)
    }

    @Test("The Trash empties itself of tasks older than the retention period")
    func expiredTrashIsPurged() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let old = try await environment.tasks.quickCapture("Old")
        _ = try await environment.tasks.moveToTrash(old.id)
        clock.advance(minutes: 20 * 24 * 60)
        let recent = try await environment.tasks.quickCapture("Recent")
        _ = try await environment.tasks.moveToTrash(recent.id)

        clock.advance(minutes: 9 * 24 * 60)  // old: 29 days in the Trash
        #expect(try await environment.tasks.purgeExpiredTrash() == 0)

        clock.advance(minutes: 1 * 24 * 60)  // old: 30 days, recent: 10 days
        #expect(try await environment.tasks.purgeExpiredTrash() == 1)
        #expect(try await environment.queries.task(id: old.id) == nil)
        #expect(try await environment.tasks.trashedTasks().map(\.id) == [recent.id])
    }

    @Test("Work logged on a trashed task leaves reports until it is restored")
    func trashedWorkLeavesReports() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Pair on incident review today")
        let start = clock.now
        _ = try await environment.tasks.start(task.id)
        clock.advance(minutes: 40)
        _ = try await environment.tasks.pause(task.id)
        let range = start.addingTimeInterval(-60)...clock.now

        #expect(try await environment.stack.sessions.sessions(in: range).count == 1)
        _ = try await environment.tasks.moveToTrash(task.id)
        #expect(try await environment.stack.sessions.sessions(in: range).isEmpty)
        #expect(try await environment.stack.events.events(in: range).isEmpty)

        _ = try await environment.tasks.restoreFromTrash(task.id)
        #expect(try await environment.stack.sessions.sessions(in: range).count == 1)
    }

    @Test("A trashed recurring occurrence is not generated again")
    func trashedOccurrenceStaysDeleted() async throws {
        let (environment, clock, _) = try await makeEnvironment()
        let template = try await environment.recurring.createTemplate(
            title: "Standup",
            categoryID: nil,
            priority: .medium,
            estimatedMinutes: 15,
            rule: .weekdays,
            startMinutes: 10 * 60
        )
        let today = try await environment.stack.tasks.tasks(matching: TaskQuery(templateID: template.id))
            .first { $0.plannedDay == clock.today }
        let occurrence = try #require(today)
        _ = try await environment.tasks.moveToTrash(occurrence.id)

        _ = try await environment.recurring.generateOccurrences()

        let live = try await environment.stack.tasks.tasks(matching: TaskQuery(templateID: template.id))
        #expect(!live.contains { $0.plannedDay == clock.today })
    }

    @Test("A JSON archive keeps trashed tasks in the Trash")
    func archiveKeepsTrash() async throws {
        let (source, _, _) = try await makeEnvironment()
        let task = try await source.tasks.quickCapture("Archived and trashed")
        _ = try await source.tasks.moveToTrash(task.id)
        let archive = try await source.backup.exportArchive()

        let (target, _, _) = try await makeEnvironment()
        try await target.importArchive(archive)

        #expect(try await target.tasks.trashedTasks().map(\.id) == [task.id])
        #expect(try await target.stack.tasks.tasks(matching: .open()).isEmpty)
    }
}

@Suite("Story points")
struct PointsWorkflowTests {
    @Test("Points are edited, stored and counted once the task is completed")
    func pointsFlowIntoVelocity() async throws {
        let clock = MutableClock(now: TestSupport.date("2026-03-03 09:00"), calendar: TestSupport.calendar)
        let environment = try await AppEnvironment.inMemory(timeSource: clock)
        let task = try await environment.tasks.quickCapture("Ship release notes today ~30m")

        let edited = try await environment.tasks.edit(task.id, TaskPatch(points: .some(5)))
        #expect(edited.points == 5)
        #expect(try await environment.queries.task(id: task.id)?.points == 5)

        var velocity = try await environment.planning.velocity(for: clock.today)
        #expect(velocity.plannedToday == 5 && velocity.completedToday == 0)

        _ = try await environment.tasks.start(task.id)
        clock.advance(minutes: 20)
        _ = try await environment.tasks.complete(task.id)
        velocity = try await environment.planning.velocity(for: clock.today)
        #expect(velocity.completedToday == 5)
        #expect(velocity.todayProgress == 1)
    }
}

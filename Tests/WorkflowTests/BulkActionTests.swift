import Foundation
import Testing
@testable import Domain
@testable import Services

@Suite("Many tasks at once")
struct BulkActionTests {
    private func makeEnvironment() async throws -> (AppEnvironment, EpochDay, RecordingNotificationService) {
        let clock = MutableClock(now: TestSupport.date("2026-03-02 08:00"), calendar: TestSupport.calendar)
        let notifications = RecordingNotificationService()
        return (try await AppEnvironment.inMemory(timeSource: clock, notifications: notifications), clock.today, notifications)
    }

    @Test("Trash closes a running session, and undo restores exactly the batch")
    func trashAndRestore() async throws {
        let (environment, today, _) = try await makeEnvironment()
        let running = try await environment.tasks.quickCapture("Running")
        let idle = try await environment.tasks.quickCapture("Idle")
        let other = try await environment.tasks.quickCapture("Other")
        _ = try await environment.tasks.start(running.id)

        let trashed = try await environment.tasks.perform(.moveToTrash, on: [running.id, idle.id])
        #expect(Set(trashed.map(\.id)) == [running.id, idle.id])
        #expect(try await environment.tasks.runningTasks().isEmpty)
        #expect(try await environment.queries.list(.all).map(\.id) == [other.id])

        try await environment.tasks.perform(.restoreFromTrash, on: trashed.map(\.id))
        #expect(try await environment.queries.list(.all).count == 3)
        #expect(try await environment.queries.task(id: running.id)?.status == .paused)
        #expect(try await environment.queries.task(id: running.id)?.plannedDay == today)
    }

    @Test("Tasks an action does not fit are left alone")
    func skipsUnfitting() async throws {
        let (environment, today, _) = try await makeEnvironment()
        let done = try await environment.tasks.quickCapture("Done")
        _ = try await environment.tasks.start(done.id)
        _ = try await environment.tasks.complete(done.id)
        let first = try await environment.tasks.quickCapture("First")
        let second = try await environment.tasks.quickCapture("Second")
        let all = [done.id, first.id, second.id]

        let tomorrow = today.adding(days: 1)
        let planned = try await environment.tasks.perform(.plan(on: tomorrow), on: all)
        #expect(planned.map(\.planOrder).sorted() == [0, 1])
        #expect(try await environment.queries.task(id: done.id)?.plannedDay == today)
        #expect(try await environment.tasks.perform(.complete, on: all).isEmpty)
        #expect(try await environment.tasks.perform(.moveToBacklog, on: all).count == 2)
        #expect(try await environment.queries.list(.backlog).count == 2)
        #expect(try await environment.tasks.perform(.reopen, on: all).map(\.id) == [done.id])
    }

    @Test("Permanent delete only reaches tasks in the Trash and withdraws reminders")
    func permanentDelete() async throws {
        let (environment, _, notifications) = try await makeEnvironment()
        let kept = try await environment.tasks.quickCapture("Kept")
        let gone = try await environment.tasks.quickCapture("Gone !critical today at 15:00")
        try await environment.tasks.perform(.moveToTrash, on: [gone.id])
        #expect(!notifications.pending.contains { $0.taskID == gone.id })
        try await environment.tasks.perform(.deletePermanently, on: [kept.id, gone.id])
        #expect(try await environment.queries.task(id: gone.id) == nil)
        #expect(try await environment.queries.task(id: kept.id) != nil)
    }
}

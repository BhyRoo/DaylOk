import Foundation
import Testing
@testable import Domain
@testable import Services

@Suite("Reminder workflow")
struct ReminderWorkflowTests {
    private func makeEnvironment(at date: String = "2026-03-02 08:00") async throws
        -> (AppEnvironment, MutableClock, RecordingNotificationService) {
        let clock = MutableClock(now: TestSupport.date(date), calendar: TestSupport.calendar)
        let notifications = RecordingNotificationService()
        let environment = try await AppEnvironment.inMemory(timeSource: clock, notifications: notifications)
        return (environment, clock, notifications)
    }

    private func task(_ environment: AppEnvironment, startingAt minutes: Int) async throws -> WorkTask {
        let task = try await environment.tasks.quickCapture("Write report today ~30m")
        return try await environment.tasks.edit(task.id, TaskPatch(scheduledStartMinutes: .some(minutes)))
    }

    @Test("Start clears start nudges and arms over-estimate; pause disarms it")
    func startAndPause() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        let task = try await task(environment, startingAt: 9 * 60)
        func kinds() -> [Reminder.Kind] { notifications.pending.filter { $0.taskID == task.id }.compactMap(\.kind) }
        #expect(kinds() == [.taskStart, .missedStart, .missedStart])

        clock.set("2026-03-02 09:00")
        _ = try await environment.tasks.start(task.id)
        #expect(kinds() == [.overEstimate, .leftRunning])
        #expect(notifications.pending.first { $0.taskID == task.id }?.fireAt == TestSupport.date("2026-03-02 09:30"))

        clock.advance(minutes: 10)
        _ = try await environment.tasks.pause(task.id)
        #expect(kinds().isEmpty)
        clock.advance(minutes: 60)
        _ = try await environment.tasks.start(task.id)
        #expect(notifications.pending.first { $0.taskID == task.id }?.fireAt == TestSupport.date("2026-03-02 10:30"))
    }

    @Test("Snooze survives a relaunch, and starting the task ends it")
    func snooze() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        let task = try await task(environment, startingAt: 9 * 60)
        clock.set("2026-03-02 09:45")
        try await environment.reminders.snooze(.missedStart, taskID: task.id)
        #expect(try await environment.attention.items().allSatisfy { $0.task?.id != task.id })

        await environment.performStartupMaintenance()
        #expect(notifications.pending.filter { $0.taskID == task.id }.map(\.fireAt) == [TestSupport.date("2026-03-02 09:55")])

        _ = try await environment.tasks.start(task.id)
        #expect(!notifications.pending.contains { $0.kind == .missedStart })
    }

    @Test("Moving a snoozed task to tomorrow drops today's snooze")
    func moveToTomorrow() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        let task = try await task(environment, startingAt: 9 * 60)
        clock.set("2026-03-02 09:45")
        try await environment.reminders.snooze(.missedStart, taskID: task.id)
        _ = try await environment.planning.addToPlan(task.id, day: clock.today.adding(days: 1))
        let days = Set(notifications.pending.filter { $0.taskID == task.id }.map { clock.epochDay($0.fireAt) })
        #expect(days == [clock.today.adding(days: 1)])
    }

    @Test("Confirming the plan stops today's planning reminders; new hours move them")
    func planning() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        await environment.performStartupMaintenance()
        func today() -> [Date] {
            notifications.pending.filter { $0.kind == .morningPlanning && clock.epochDay($0.fireAt) == clock.today }.map(\.fireAt)
        }
        #expect(today().first == TestSupport.date("2026-03-02 09:00"))
        #expect(today().count == 3)

        _ = try await environment.planning.setWorkingHours(WorkingHours(startMinutes: 600, endMinutes: 1080), for: clock.today)
        #expect(today().first == TestSupport.date("2026-03-02 10:00"))

        _ = try await environment.planning.confirmPlan(day: clock.today)
        #expect(today().isEmpty)
    }

    @Test("Rebuilding never duplicates")
    func noDuplicates() async throws {
        let (environment, _, notifications) = try await makeEnvironment()
        _ = try await task(environment, startingAt: 9 * 60)
        await environment.performStartupMaintenance()
        let first = notifications.pending.map(\.fireAt)
        await environment.performStartupMaintenance()
        await environment.reminders.scheduleRoutines()
        #expect(notifications.pending.map(\.fireAt) == first)
    }

    @Test("A deadline that passes is announced by the schedule, not twice")
    func overdueOnce() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        let task = try await environment.tasks.quickCapture("Send report !high today")
        _ = try await environment.tasks.edit(task.id, TaskPatch(dueAt: TestSupport.date("2026-03-02 10:00")))
        clock.set("2026-03-02 10:05")
        await environment.performStartupMaintenance()
        #expect(!notifications.pending.contains { $0.isImmediate && $0.kind == .overdue })
    }

    @Test("After the Mac was off: one digest, plus planning")
    func catchUp() async throws {
        let (environment, clock, notifications) = try await makeEnvironment()
        for minutes in [540, 560, 580] { _ = try await task(environment, startingAt: minutes) }
        let late = try await environment.tasks.quickCapture("Send report !high today")
        _ = try await environment.tasks.edit(late.id, TaskPatch(dueAt: TestSupport.date("2026-03-02 10:00")))

        clock.set("2026-03-02 11:00")
        await environment.performStartupMaintenance(missedSince: TestSupport.date("2026-03-02 08:30"))
        let immediate = notifications.pending.filter(\.isImmediate)
        #expect(immediate.map(\.category).sorted { $0.rawValue < $1.rawValue } == [.digest, .planning])
        #expect(immediate.first { $0.category == .digest }?.title.hasPrefix("4 reminders") == true)
    }

    @Test("Only a restart since Kynora last ran counts as missed")
    func missedSince() {
        let early = Date(timeIntervalSince1970: 1_000), later = Date(timeIntervalSince1970: 2_000)
        #expect(SessionHistory.missedSince(lastActive: early, bootedAt: later) == early)
        #expect(SessionHistory.missedSince(lastActive: later, bootedAt: early) == nil)
        #expect(SessionHistory.missedSince(lastActive: nil, bootedAt: later) == nil)
        #expect(SessionHistory.bootedAt.map { $0 < Date() } == true)
    }

    @Test("Start and Complete are never offered together")
    func buttons() {
        for category in NotificationCategory.allCases {
            #expect(!(category.actions.contains(.start) && category.actions.contains(.complete)))
        }
    }
}

@Suite("Automatic backup")
struct AutoBackupWorkflowTests {
    private func makeEnvironment(_ change: (inout BackupPreferences) -> Void = { _ in }) async throws
        -> (environment: AppEnvironment, clock: MutableClock, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kynora-backup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var settings = AppSettings.default
        settings.backup.isEnabled = true
        settings.backup.folderPath = folder.path
        change(&settings.backup)
        let clock = MutableClock(now: TestSupport.date("2026-03-02 17:30"), calendar: TestSupport.calendar)
        return (try await AppEnvironment.inMemory(timeSource: clock, settings: settings), clock, folder)
    }

    private func backups(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    @Test("Backs up once a day and restores tasks with their attachment files")
    func roundTrip() async throws {
        let (source, clock, folder) = try await makeEnvironment()
        defer { try? FileManager.default.removeItem(at: folder) }
        let task = try await source.tasks.quickCapture("Task with a file")
        let file = try await source.attachments.addData(taskID: task.id, data: Data("hello".utf8), displayName: "a.txt", kind: .file)

        #expect(await source.runAutomaticBackupIfDue())
        #expect(await !source.runAutomaticBackupIfDue())
        clock.advance(minutes: 24 * 60)
        #expect(await source.runAutomaticBackupIfDue())
        #expect(try backups(folder).count == 2) // and no .partial left behind

        let target = try await AppEnvironment.inMemory()
        let own = try await target.tasks.quickCapture("Mine")
        let ownFile = try await target.attachments.addData(taskID: own.id, data: Data("mine".utf8), displayName: "b.txt", kind: .file)
        try await target.restoreBackup(from: folder.appendingPathComponent(try backups(folder)[0]))
        #expect(try await target.queries.task(id: task.id)?.title == "Task with a file")
        #expect(try Data(contentsOf: target.attachments.url(for: file)) == Data("hello".utf8))
        // Restoring adds files; it never removes any.
        #expect(FileManager.default.fileExists(atPath: target.attachments.url(for: ownFile).path))
    }

    @Test("Retention removes old automatic backups only")
    func retention() async throws {
        let (environment, clock, folder) = try await makeEnvironment { $0.retentionDays = 7 }
        defer { try? FileManager.default.removeItem(at: folder) }
        let stranger = folder.appendingPathComponent("Holiday.kynorabackup")
        try FileManager.default.createDirectory(at: stranger, withIntermediateDirectories: true)

        #expect(await environment.runAutomaticBackupIfDue())
        clock.advance(minutes: 60)
        try await environment.autoBackup.backUpNow()
        clock.advance(minutes: 10 * 24 * 60)
        #expect(await environment.runAutomaticBackupIfDue())

        let names = try backups(folder)
        #expect(names.contains("Holiday.kynorabackup"))
        #expect(names.filter { $0.hasPrefix("Kynora 2026-03-02") }.count == 1) // the manual one
        #expect(names.count == 3)
        #expect(await environment.autoBackup.status().count == 2)
    }

    @Test("A missing folder fails visibly, is not recreated, and is retried later")
    func missingFolder() async throws {
        let (environment, clock, folder) = try await makeEnvironment()
        try FileManager.default.removeItem(at: folder)
        guard case .failed(_, isFirst: true) = await environment.autoBackup.runIfDue() else {
            Issue.record("expected a failure")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(await environment.autoBackup.status().failure != nil)
        #expect(await environment.autoBackup.runIfDue() == .notDue)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        clock.advance(minutes: 61)
        #expect(await environment.autoBackup.runIfDue() == .succeeded)
        #expect(await environment.autoBackup.status().failure == nil)
    }

    @Test("Attachments can be left out")
    func withoutAttachments() async throws {
        let (environment, _, folder) = try await makeEnvironment { $0.includesAttachments = false }
        defer { try? FileManager.default.removeItem(at: folder) }
        let task = try await environment.tasks.quickCapture("Task with a file")
        _ = try await environment.attachments.addData(taskID: task.id, data: Data("x".utf8), displayName: "a.txt", kind: .file)
        #expect(await environment.runAutomaticBackupIfDue())
        let package = folder.appendingPathComponent(try backups(folder)[0])
        #expect(try backups(package) == ["kynora.sqlite", "manifest.json"])
    }
}

import Foundation
import Testing
@testable import Domain
@testable import Persistence
@testable import Services

@Suite("Erasing data")
struct EraseDataTests {
    private func makeEnvironment() async throws -> (environment: AppEnvironment, notifications: RecordingNotificationService, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kynora-erase-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var settings = AppSettings.default
        settings.backup.folderPath = folder.path
        settings.backup.includesAttachments = false
        settings.defaultEstimateMinutes = 45
        settings.dailyReviewReminderEnabled = false
        settings.morningPlanningReminderEnabled = false
        let notifications = RecordingNotificationService()
        let clock = MutableClock(now: TestSupport.date("2026-03-02 08:00"), calendar: TestSupport.calendar)
        return (try await AppEnvironment.inMemory(timeSource: clock, settings: settings, notifications: notifications), notifications, folder)
    }

    /// Something in every table.
    private func fill(_ environment: AppEnvironment) async throws -> (task: WorkTask, file: TaskAttachment) {
        let task = try await environment.tasks.quickCapture("Own task !high today at 15:00")
        let file = try await environment.attachments.addData(taskID: task.id, data: Data("x".utf8), displayName: "a.txt", kind: .file)
        _ = try await environment.tasks.start(task.id)
        try await environment.tasks.addProgressNote(task.id, body: "note")
        _ = try await environment.planning.confirmPlan(day: environment.timeSource.today)
        _ = try await environment.recurring.createTemplate(
            title: "Weekly", categoryID: nil, priority: .medium, estimatedMinutes: 10,
            rule: .daily(interval: 1), startMinutes: 600
        )
        _ = try await environment.categoriesService.create(name: "Mine", colorHex: "#0A84FF", symbolName: "folder")
        let trashed = try await environment.tasks.quickCapture("Trashed")
        _ = try await environment.tasks.moveToTrash(trashed.id)
        return (task, file)
    }

    private func count(_ environment: AppEnvironment, _ table: String) async throws -> Int {
        try await environment.stack.database.query("SELECT COUNT(*) AS n FROM \(table);").first?.int("n") ?? -1
    }

    private static let workTables = [
        "tasks", "work_sessions", "task_events", "notes", "daily_plans", "recurrence_templates", "reminders", "attachments",
    ]

    @Test("Tasks only: work goes, categories and settings stay, and the backup brings it back")
    func workOnly() async throws {
        let (environment, notifications, folder) = try await makeEnvironment()
        defer { try? FileManager.default.removeItem(at: folder) }
        let own = try await fill(environment)
        #expect(!notifications.pending.isEmpty)

        let safetyCopy = try await environment.eraseData(.work)
        for table in Self.workTables { #expect(try await count(environment, table) == 0, "\(table)") }
        #expect(notifications.pending.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: environment.attachments.url(for: own.file).path))
        #expect(environment.settings.defaultEstimateMinutes == 45)
        #expect(try await environment.categoriesService.all().contains { $0.name == "Mine" })

        try await environment.restoreBackup(from: safetyCopy)
        #expect(try await environment.queries.task(id: own.task.id)?.title == own.task.title)
        // Included although the setting leaves attachments out.
        #expect(FileManager.default.fileExists(atPath: environment.attachments.url(for: own.file).path))
    }

    @Test("Everything: back to a first launch")
    func everything() async throws {
        let (environment, _, folder) = try await makeEnvironment()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await fill(environment)
        try await environment.eraseData(.everything)
        for table in Self.workTables { #expect(try await count(environment, table) == 0, "\(table)") }
        #expect(environment.settings == .default)
        #expect(try await environment.categoriesService.all().map(\.name).sorted() == TaskCategory.defaults().map(\.name).sorted())
        _ = try await environment.tasks.quickCapture("First task")
    }

    @Test("When the backup fails, nothing is erased")
    func backupFailure() async throws {
        let (environment, _, folder) = try await makeEnvironment()
        let own = try await fill(environment)
        try FileManager.default.removeItem(at: folder)
        await #expect(throws: (any Error).self) { try await environment.eraseData(.everything) }
        await #expect(throws: (any Error).self) { try await environment.removeSampleData() }
        #expect(try await environment.queries.task(id: own.task.id) != nil)
    }

    @Test("Removing sample tasks leaves the user's own")
    func sampleOnly() async throws {
        let (environment, _, folder) = try await makeEnvironment()
        defer { try? FileManager.default.removeItem(at: folder) }
        let own = try await environment.tasks.quickCapture("Own task")
        try await DemoData().seed(into: environment)
        #expect(try await DemoData.taskCount(in: environment) > 30)
        try await environment.removeSampleData()
        #expect(try await DemoData.taskCount(in: environment) == 0)
        #expect(try await count(environment, "tasks") == 1)
        #expect(try await environment.queries.task(id: own.id) != nil)
    }
}

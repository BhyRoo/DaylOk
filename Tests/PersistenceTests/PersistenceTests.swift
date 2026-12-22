import Foundation
import Testing
@testable import Domain
@testable import Persistence

@Suite("Persistence")
struct PersistenceTests {
    private func makeStack() async throws -> DatabaseStack {
        try await DatabaseStack.inMemory()
    }

    @Test("Migrations bring a fresh database to the latest version")
    func migrations() async throws {
        let database = try SQLiteDatabase(path: ":memory:")
        #expect(try await database.userVersion() == 0)
        let version = try await Migrator().migrate(database)
        #expect(version == Migrator().latestVersion)
        #expect(try await database.integrityCheck())

        // Re-running is a no-op rather than an error.
        let again = try await Migrator().migrate(database)
        #expect(again == version)
    }

    @Test("A saved task round-trips with every field intact")
    func taskRoundTrip() async throws {
        let stack = try await makeStack()
        let categories = try await stack.categories.all(includeArchived: false)
        let category = try #require(categories.first)

        let task = WorkTask(
            title: "Check PostgreSQL replication status",
            details: "Primary and both replicas",
            categoryID: category.id,
            categoryNameSnapshot: category.name,
            priority: .high,
            status: .planned,
            plannedDay: EpochDay(20_000),
            scheduledStartMinutes: 9 * 60,
            dueAt: Date(timeIntervalSince1970: 1_700_000_000),
            estimatedMinutes: 15,
            completionPercent: 40,
            recurrence: .weekdays,
            planOrder: 3,
            carriedOverCount: 1,
            delayReason: "Waiting on access"
        )
        try await stack.tasks.save(task)

        let loaded = try #require(try await stack.tasks.task(id: task.id))
        #expect(loaded.title == task.title)
        #expect(loaded.priority == .high)
        #expect(loaded.status == .planned)
        #expect(loaded.plannedDay == EpochDay(20_000))
        #expect(loaded.scheduledStartMinutes == 9 * 60)
        #expect(loaded.estimatedMinutes == 15)
        #expect(loaded.completionPercent == 40)
        #expect(loaded.recurrence == .weekdays)
        #expect(loaded.carriedOverCount == 1)
        #expect(loaded.delayReason == "Waiting on access")
        #expect(abs(loaded.dueAt!.timeIntervalSince1970 - 1_700_000_000) < 0.001)
    }

    @Test("Deleting a category keeps its tasks and their readable name")
    func deletingCategoryPreservesHistory() async throws {
        let stack = try await makeStack()
        let category = TaskCategory(name: "Temporary")
        try await stack.categories.save(category)

        let task = WorkTask(title: "Rotate credentials", categoryID: category.id)
        try await stack.tasks.save(task)
        try await stack.categories.delete(id: category.id)

        let loaded = try #require(try await stack.tasks.task(id: task.id))
        #expect(loaded.categoryID == nil)
        #expect(loaded.categoryNameSnapshot == "Temporary")
        #expect(try await stack.categories.category(id: category.id) == nil)
    }

    @Test("Merging a category repoints its tasks")
    func mergeCategories() async throws {
        let stack = try await makeStack()
        let source = TaskCategory(name: "Infra")
        let destination = TaskCategory(name: "Infrastructure 2")
        try await stack.categories.save(source)
        try await stack.categories.save(destination)

        let task = WorkTask(title: "Patch kernel", categoryID: source.id)
        try await stack.tasks.save(task)
        try await stack.categories.merge(source: source.id, into: destination.id)

        let loaded = try #require(try await stack.tasks.task(id: task.id))
        #expect(loaded.categoryID == destination.id)
        #expect(try await stack.categories.category(id: source.id) == nil)
    }

    @Test("Task queries filter by status, day, priority and text")
    func queries() async throws {
        let stack = try await makeStack()
        let today = EpochDay(20_100)
        try await stack.tasks.save([
            WorkTask(title: "Deploy service", priority: .critical, status: .planned, plannedDay: today),
            WorkTask(title: "Write runbook", priority: .low, status: .backlog),
            WorkTask(title: "Deploy hotfix", priority: .high, status: .completed, plannedDay: today),
        ])

        #expect(try await stack.tasks.tasks(matching: .planned(on: today)).count == 2)
        #expect(try await stack.tasks.tasks(matching: .backlog()).count == 1)
        #expect(try await stack.tasks.tasks(matching: TaskQuery(searchText: "deploy")).count == 2)
        #expect(try await stack.tasks.tasks(matching: TaskQuery(priorities: [.critical])).count == 1)
        #expect(try await stack.tasks.count(matching: TaskQuery(statuses: [.completed])) == 1)
    }

    @Test("Occurrence keys make recurring generation idempotent")
    func occurrenceUniqueness() async throws {
        let stack = try await makeStack()
        let template = RecurrenceTemplate(title: "Database health check", rule: .weekdays)
        try await stack.templates.save(template)

        let first = WorkTask(title: "Database health check", templateID: template.id, occurrenceKey: "20100")
        try await stack.tasks.save(first)

        let duplicate = WorkTask(title: "Database health check", templateID: template.id, occurrenceKey: "20100")
        await #expect(throws: DomainError.self) {
            try await stack.tasks.save(duplicate)
        }
        #expect(try await stack.tasks.occurrenceKeys(templateID: template.id) == ["20100"])
    }

    @Test("Work sessions and events are written atomically with the task")
    func atomicWrite() async throws {
        let stack = try await makeStack()
        let task = WorkTask(title: "Investigate latency")
        let event = TaskEvent(taskID: task.id, kind: .created, at: Date())
        let session = WorkSession(taskID: task.id, startedAt: Date())
        try await stack.writer.commit(tasks: [task], events: [event], sessions: [session])

        #expect(try await stack.events.events(taskID: task.id).count == 1)
        #expect(try await stack.sessions.sessions(taskID: task.id).count == 1)
        #expect(try await stack.sessions.runningSession()?.taskID == task.id)
    }

    @Test("Deleting a task cascades to its sessions but the event log survives")
    func cascade() async throws {
        let stack = try await makeStack()
        let task = WorkTask(title: "Temp")
        try await stack.writer.commit(
            tasks: [task],
            events: [TaskEvent(taskID: task.id, kind: .created, at: Date())],
            sessions: [WorkSession(taskID: task.id, startedAt: Date())]
        )
        try await stack.tasks.delete(id: task.id)

        #expect(try await stack.sessions.sessions(taskID: task.id).isEmpty)
        #expect(try await stack.events.events(taskID: task.id).count == 1)
    }

    @Test("Attachment metadata round-trips and cascades with its task")
    func attachmentRoundTrip() async throws {
        let stack = try await makeStack()
        let task = WorkTask(title: "Investigate outage")
        try await stack.tasks.save(task)

        let attachment = TaskAttachment(
            taskID: task.id,
            kind: .screenshot,
            displayName: "Screenshot 2026-03-02.png",
            storedName: "abc123.png",
            byteSize: 48_000
        )
        try await stack.attachments.save(attachment)

        let loaded = try await stack.attachments.attachments(taskID: task.id)
        #expect(loaded.count == 1)
        #expect(loaded.first?.displayName == "Screenshot 2026-03-02.png")
        #expect(loaded.first?.kind == .screenshot)
        #expect(loaded.first?.byteSize == 48_000)

        // Deleting the task cascades to its attachment rows — nothing orphaned.
        try await stack.tasks.delete(id: task.id)
        #expect(try await stack.attachments.attachments(taskID: task.id).isEmpty)
    }

    @Test("Settings round-trip through the key/value table")
    func settingsRoundTrip() async throws {
        let stack = try await makeStack()
        #expect(try await stack.settings.load() == .default)

        var settings = AppSettings.default
        settings.workdayEndMinutes = 19 * 60
        settings.maxCriticalTasksPerDay = 2
        try await stack.settings.save(settings)

        let loaded = try await stack.settings.load()
        #expect(loaded.workdayEndMinutes == 19 * 60)
        #expect(loaded.maxCriticalTasksPerDay == 2)
        #expect(loaded.dailyCapacityMinutes == 10 * 60)
    }

    @Test("Data survives closing and reopening the database file")
    func survivesRestart() async throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kynora-restart-\(UUID().uuidString)/kynora.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let stack = try await DatabaseStack.open(at: url)
        let task = WorkTask(title: "Persisted across launches", priority: .critical)
        try await stack.tasks.save(task)
        await stack.close()

        let reopened = try await DatabaseStack.open(at: url)
        let loaded = try #require(try await reopened.tasks.task(id: task.id))
        #expect(loaded.title == "Persisted across launches")
        #expect(loaded.priority == .critical)
        // Seeding must not run twice.
        #expect(try await reopened.categories.all(includeArchived: true).count == TaskCategory.defaults().count)
        await reopened.close()
    }

    @Test("JSON archive exports and re-imports the whole database")
    func archiveRoundTrip() async throws {
        let stack = try await makeStack()
        let task = WorkTask(title: "Archive me", priority: .high)
        try await stack.writer.commit(
            tasks: [task],
            events: [TaskEvent(taskID: task.id, kind: .created, at: Date())],
            notes: [Note(taskID: task.id, day: EpochDay(20_000), kind: .progress, body: "Half done")]
        )
        let data = try await BackupService(stack: stack, databaseURL: URL(fileURLWithPath: ":memory:"))
            .exportArchive()

        let fresh = try await makeStack()
        try await BackupService(stack: fresh, databaseURL: URL(fileURLWithPath: ":memory:"))
            .importArchive(data)

        #expect(try await fresh.tasks.task(id: task.id)?.title == "Archive me")
        #expect(try await fresh.notes.notes(taskID: task.id).count == 1)
    }
}

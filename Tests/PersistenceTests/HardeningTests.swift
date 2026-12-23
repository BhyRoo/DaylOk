import Foundation
import Testing
@testable import Domain
@testable import Persistence

private func temporaryDatabaseURL(_ label: String) -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("kynora-\(label)-\(UUID().uuidString)/kynora.sqlite")
}

private func cleanUp(_ url: URL) {
    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
}

@Suite("Migrations")
struct MigrationTests {
    @Test("A migration failing midway leaves user_version unchanged and the connection usable")
    func failedMigrationRollsBack() async throws {
        let database = try SQLiteDatabase(path: ":memory:")
        let good = Migration(version: 1, name: "good", sql: "CREATE TABLE a (x INTEGER);")
        let bad = Migration(version: 2, name: "bad", sql: """
        CREATE TABLE b (x INTEGER);
        INSERT INTO table_that_does_not_exist VALUES (1);
        """)

        await #expect(throws: DomainError.self) {
            try await Migrator(migrations: [good, bad]).migrate(database)
        }
        #expect(try await database.userVersion() == 1)
        // The half of the failed script that did run was rolled back too.
        #expect(try await database.query("SELECT name FROM sqlite_master WHERE name = 'b';").isEmpty)

        // No transaction was left open: new transactions and reads work.
        try await database.executeBatch([Statement("INSERT INTO a (x) VALUES (?);", [.int(7)])])
        #expect(try await database.scalarInt("SELECT COUNT(*) FROM a;") == 1)

        // Fixing the migration lets it apply on the next launch.
        let fixed = Migration(version: 2, name: "fixed", sql: "CREATE TABLE b (x INTEGER);")
        #expect(try await Migrator(migrations: [good, fixed]).migrate(database) == 2)
        #expect(try await database.userVersion() == 2)
    }

    @Test("A database from a newer app version is refused, not silently used")
    func newerSchemaRefused() async throws {
        let database = try SQLiteDatabase(path: ":memory:")
        try await database.setUserVersion(Migrator().latestVersion + 1)
        await #expect(throws: DomainError.self) {
            try await Migrator().migrate(database)
        }
    }

    @Test("Running sessions are served by a partial index")
    func runningSessionIndex() async throws {
        let stack = try await DatabaseStack.inMemory()
        let rows = try await stack.database.query(
            "SELECT sql FROM sqlite_master WHERE name = 'idx_sessions_running';"
        )
        #expect(rows.first?.string("sql")?.contains("ended_at IS NULL") == true)
    }
}

@Suite("SQLite hardening")
struct SQLiteHardeningTests {
    @Test("Connection pragmas are actually in effect")
    func pragmas() async throws {
        let url = temporaryDatabaseURL("pragmas")
        defer { cleanUp(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: url.path)
        #expect(try await database.query("PRAGMA journal_mode;").first?[index: 0] == .text("wal"))
        #expect(try await database.scalarInt("PRAGMA foreign_keys;") == 1)
        await database.close()
    }

    @Test("Opening a file that is not SQLite fails up front")
    func notADatabase() throws {
        let url = temporaryDatabaseURL("junk")
        defer { cleanUp(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 8_192).write(to: url)
        #expect(throws: DomainError.self) { try SQLiteDatabase(path: url.path) }
    }

    @Test("scalarInt reads the first column by position")
    func scalarIntByPosition() async throws {
        let database = try SQLiteDatabase(path: ":memory:")
        #expect(try await database.scalarInt("SELECT 42;") == 42)
        #expect(try await database.scalarInt("SELECT 5 AS anything, 9 AS value;") == 5)
    }

    @Test("Cached statements stay correct across many distinct queries and rebinding")
    func statementCache() async throws {
        let stack = try await DatabaseStack.inMemory()
        let tasks = (0..<100).map { WorkTask(title: "Task \($0)", priority: .low) }
        try await stack.tasks.save(tasks)
        for (index, task) in tasks.enumerated() {
            // The same SQL rebinds; distinct LIMITs overflow the cache.
            #expect(try await stack.tasks.task(id: task.id)?.title == "Task \(index)")
            #expect(try await stack.tasks.tasks(matching: TaskQuery(limit: index + 1)).count == index + 1)
        }
    }

    @Test("A parameter-count mismatch is an error rather than a silent NULL")
    func parameterCount() async throws {
        let database = try SQLiteDatabase(path: ":memory:")
        await #expect(throws: DomainError.self) {
            try await database.query("SELECT ? + ?;", [.int(1)])
        }
    }

    @Test("LIKE wildcards typed by the user match literally")
    func likeEscaping() async throws {
        let stack = try await DatabaseStack.inMemory()
        try await stack.tasks.save([
            WorkTask(title: "Reach 100% coverage"),
            WorkTask(title: "Reach 1000 users"),
            WorkTask(title: "rename snake_case"),
            WorkTask(title: "rename snakeXcase"),
            WorkTask(title: #"path C:\temp"#),
        ])
        #expect(try await stack.tasks.tasks(matching: TaskQuery(searchText: "100%")).map(\.title) == ["Reach 100% coverage"])
        #expect(try await stack.tasks.tasks(matching: TaskQuery(searchText: "snake_case")).count == 1)
        #expect(try await stack.tasks.tasks(matching: TaskQuery(searchText: #"C:\temp"#)).count == 1)
        #expect(try await stack.tasks.tasks(matching: TaskQuery(searchText: "REACH")).count == 2)

        try await stack.notes.save(Note(day: EpochDay(1), kind: .standalone, body: "50% done"))
        try await stack.notes.save(Note(day: EpochDay(1), kind: .standalone, body: "500 done"))
        #expect(try await stack.notes.search("50%", limit: 10).map(\.body) == ["50% done"])
    }

    @Test("Batch lookups return the same rows as per-id lookups")
    func batchLookups() async throws {
        let stack = try await DatabaseStack.inMemory()
        let first = WorkTask(title: "First")
        let second = WorkTask(title: "Second")
        let unrelated = WorkTask(title: "Unrelated")
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        try await stack.writer.commit(
            tasks: [first, second, unrelated],
            events: [
                TaskEvent(taskID: second.id, kind: .created, at: start),
                TaskEvent(taskID: first.id, kind: .created, at: start.addingTimeInterval(1)),
            ],
            sessions: [
                WorkSession(taskID: second.id, startedAt: start.addingTimeInterval(60), endedAt: start.addingTimeInterval(120)),
                WorkSession(taskID: first.id, startedAt: start, endedAt: start.addingTimeInterval(30)),
                WorkSession(taskID: unrelated.id, startedAt: start),
            ]
        )

        let ordered = try await stack.tasks.tasks(ids: [second.id, TaskID(), first.id, second.id])
        #expect(ordered.map(\.id) == [second.id, first.id])

        let sessions = try await stack.sessions.sessions(taskIDs: [first.id, second.id])
        #expect(sessions.map(\.taskID) == [first.id, second.id])
        #expect(try await stack.events.events(taskIDs: [first.id, second.id]).map(\.taskID) == [second.id, first.id])
        #expect(try await stack.sessions.sessions(taskIDs: []).isEmpty)

        // Large id lists are chunked below SQLite's parameter limit.
        let many = (0..<1_200).map { _ in TaskID() } + [first.id]
        #expect(try await stack.tasks.tasks(ids: many).map(\.id) == [first.id])
    }

    @Test("A template with an unreadable rule is skipped, not fatal")
    func corruptTemplateIsSkipped() async throws {
        let stack = try await DatabaseStack.inMemory()
        let good = RecurrenceTemplate(title: "Good", rule: .weekdays)
        let broken = RecurrenceTemplate(title: "Broken", rule: .weekdays)
        try await stack.templates.save(good)
        try await stack.templates.save(broken)
        try await stack.database.execute(
            "UPDATE recurrence_templates SET rule = 'not json' WHERE id = ?;", [.text(broken.id.rawValue)]
        )

        #expect(try await stack.templates.all(includeInactive: true).map(\.id) == [good.id])
        #expect(try await stack.templates.template(id: broken.id) == nil)
    }
}

@Suite("Backup and restore")
struct BackupTests {
    @Test("Restoring a file that is not SQLite fails without touching the live database")
    func restoreRejectsJunk() async throws {
        let url = temporaryDatabaseURL("restore-junk")
        defer { cleanUp(url) }
        let stack = try await DatabaseStack.open(at: url)
        let task = WorkTask(title: "Keep me")
        try await stack.tasks.save(task)

        let junk = url.deletingLastPathComponent().appendingPathComponent("junk.sqlite")
        try Data("definitely not a database".utf8).write(to: junk)
        let service = BackupService(stack: stack, databaseURL: url)
        await #expect(throws: DomainError.self) { try await service.restore(from: junk) }

        // The live database still has its data and still accepts writes.
        #expect(try await stack.tasks.task(id: task.id)?.title == "Keep me")
        try await stack.tasks.save(WorkTask(title: "Still writable"))
        #expect(try await stack.database.integrityCheck())
        await stack.close()

        let reopened = try await DatabaseStack.open(at: url)
        #expect(try await reopened.tasks.task(id: task.id) != nil)
        await reopened.close()
    }

    @Test("Restoring a backup from a newer schema is refused")
    func restoreRejectsNewerSchema() async throws {
        let url = temporaryDatabaseURL("restore-newer")
        defer { cleanUp(url) }
        let stack = try await DatabaseStack.open(at: url)

        let newerURL = url.deletingLastPathComponent().appendingPathComponent("newer.sqlite")
        let newer = try SQLiteDatabase(path: newerURL.path)
        try await Migrator().migrate(newer)
        try await newer.setUserVersion(Migrator().latestVersion + 1)
        await newer.close()

        await #expect(throws: DomainError.self) {
            try await BackupService(stack: stack, databaseURL: url).restore(from: newerURL)
        }
        #expect(try await stack.database.userVersion() == Migrator().latestVersion)
        await stack.close()
    }

    @Test("Backup then restore brings the data back and keeps the stack usable")
    func backupRestoreRoundTrip() async throws {
        let url = temporaryDatabaseURL("roundtrip")
        defer { cleanUp(url) }
        let stack = try await DatabaseStack.open(at: url)
        let service = BackupService(stack: stack, databaseURL: url)

        let kept = WorkTask(title: "Before backup")
        try await stack.writer.commit(
            tasks: [kept],
            sessions: [WorkSession(taskID: kept.id, startedAt: Date())]
        )
        let backupURL = url.deletingLastPathComponent().appendingPathComponent("backup.sqlite")
        try await service.backup(to: backupURL)
        // Backing up over an existing file replaces it.
        try await service.backup(to: backupURL)

        let discarded = WorkTask(title: "After backup")
        try await stack.tasks.save(discarded)

        try await service.restore(from: backupURL)
        #expect(try await stack.tasks.task(id: kept.id)?.title == "Before backup")
        #expect(try await stack.tasks.task(id: discarded.id) == nil)
        #expect(try await stack.sessions.sessions(taskID: kept.id).count == 1)

        // Same connection, still writable, still WAL, still enforcing FKs.
        try await stack.tasks.save(WorkTask(title: "After restore"))
        #expect(try await stack.database.query("PRAGMA journal_mode;").first?[index: 0] == .text("wal"))
        #expect(try await stack.database.scalarInt("PRAGMA foreign_keys;") == 1)
        #expect(try await stack.database.integrityCheck())
        await stack.close()

        let reopened = try await DatabaseStack.open(at: url)
        #expect(try await reopened.tasks.task(id: kept.id) != nil)
        #expect(try await reopened.tasks.task(id: discarded.id) == nil)
        await reopened.close()
    }
}

@Suite("JSON archive")
struct ArchiveTests {
    private func populate(_ stack: DatabaseStack) async throws {
        let category = TaskCategory(name: "Ops")
        try await stack.categories.save(category)
        let template = RecurrenceTemplate(title: "Daily check", categoryID: category.id, rule: .weekdays)
        let task = WorkTask(
            title: "Archive me",
            categoryID: category.id,
            categoryNameSnapshot: "Ops",
            priority: .high,
            recurrence: .weekdays,
            templateID: template.id,
            occurrenceKey: "20000"
        )
        let other = WorkTask(title: "Second", status: .completed)
        try await stack.writer.commit(
            tasks: [task, other],
            events: [TaskEvent(taskID: task.id, kind: .created, at: Date())],
            sessions: [WorkSession(taskID: task.id, startedAt: Date(), endedAt: Date().addingTimeInterval(90), note: "focus")],
            notes: [Note(taskID: task.id, day: EpochDay(20_000), kind: .progress, body: "Half done")],
            plans: [DailyPlan(day: EpochDay(20_000), capacityMinutes: 420, confirmedAt: Date(), summary: "ok")],
            templates: [template],
            reminders: [
                Reminder(taskID: task.id, fireAt: Date().addingTimeInterval(3_600), kind: .beforeDeadline),
                Reminder(fireAt: Date().addingTimeInterval(7_200), kind: .dailyReview),
            ]
        )
        try await stack.attachments.save(
            TaskAttachment(taskID: task.id, kind: .file, displayName: "log.txt", storedName: "x.txt", byteSize: 12)
        )
        var changes = ChangeSet()
        let project = Project(title: "Launch", targetDay: EpochDay(20_100), createdAt: Date())
        let habit = Habit(title: "Read", schedule: .weekly(times: 3), startDay: EpochDay(19_990))
        var assigned = other
        assigned.projectID = project.id
        changes.tasks = [assigned]
        changes.projects = [project]
        changes.checklist = [ChecklistItem(taskID: task.id, title: "Step", createdAt: Date(), doneAt: Date())]
        changes.habits = [habit]
        changes.habitChecks = [HabitCheck(habitID: habit.id, day: EpochDay(20_000))]
        try await stack.writer.commit(changes)
        var settings = AppSettings.default
        settings.workdayEndMinutes = 19 * 60
        try await stack.settings.save(settings)
        try await stack.templates.recordDecision(signature: "sig-1", decision: .dismissed, at: Date())
    }

    private func decode(_ data: Data) throws -> BackupService.Archive {
        try BackupService.decodeArchive(data)
    }

    @Test("Export → import into an empty database → export yields identical data")
    func roundTripIsIdentical() async throws {
        let source = try await DatabaseStack.inMemory()
        try await populate(source)
        let first = try await BackupService(stack: source, databaseURL: URL(fileURLWithPath: ":memory:")).exportArchive()

        let url = temporaryDatabaseURL("archive")
        defer { cleanUp(url) }
        let target = try await DatabaseStack.open(at: url, seedDefaults: false)
        let service = BackupService(stack: target, databaseURL: url)
        try await service.importArchive(first)
        let second = try await service.exportArchive()
        await target.close()

        var original = try decode(first)
        let restored = try decode(second)
        #expect(original.version == BackupService.archiveVersion)
        #expect(original.reminders.count == 2)
        #expect(original.attachments.count == 1)
        #expect(original.decisions.count == 1)
        #expect(original.settings?.workdayEndMinutes == 19 * 60)
        original.exportedAt = restored.exportedAt
        #expect(original == restored)
    }

    @Test("Importing twice is idempotent")
    func importTwice() async throws {
        let source = try await DatabaseStack.inMemory()
        try await populate(source)
        let data = try await BackupService(stack: source, databaseURL: URL(fileURLWithPath: ":memory:")).exportArchive()

        let target = try await DatabaseStack.inMemory()
        let service = BackupService(stack: target, databaseURL: URL(fileURLWithPath: ":memory:"))
        try await service.importArchive(data)
        try await service.importArchive(data)
        #expect(try await target.tasks.count(matching: TaskQuery()) == 2)
        #expect(try await target.events.events(in: Date.distantPast...Date.distantFuture).count == 1)
    }

    @Test("Unknown category ids are cleared instead of failing the import")
    func unknownCategoryNulled() async throws {
        let source = try await DatabaseStack.inMemory()
        let task = WorkTask(title: "Orphan", categoryID: CategoryID(), categoryNameSnapshot: "Gone")
        let service = BackupService(stack: source, databaseURL: URL(fileURLWithPath: ":memory:"))
        try await source.tasks.save(WorkTask(title: "placeholder"))
        var archive = try decode(try await service.exportArchive())
        archive.tasks = [task]

        let target = try await DatabaseStack.inMemory()
        try await BackupService(stack: target, databaseURL: URL(fileURLWithPath: ":memory:"))
            .importArchive(try BackupService.encodeArchive(archive))

        let loaded = try #require(try await target.tasks.task(id: task.id))
        #expect(loaded.categoryID == nil)
        #expect(loaded.categoryNameSnapshot == "Gone")
    }

    @Test("A failing import writes nothing")
    func importIsAtomic() async throws {
        let template = RecurrenceTemplate(title: "T", rule: .weekdays)
        // Same template occurrence twice violates the unique occurrence index.
        let archive = BackupService.Archive(
            version: 1,
            exportedAt: Date(),
            categories: [],
            tasks: [
                WorkTask(title: "A", templateID: template.id, occurrenceKey: "1"),
                WorkTask(title: "B", templateID: template.id, occurrenceKey: "1"),
            ],
            sessions: [],
            events: [],
            notes: [Note(day: EpochDay(1), kind: .standalone, body: "should not land")],
            plans: [],
            templates: [template]
        )
        let target = try await DatabaseStack.inMemory()
        await #expect(throws: DomainError.self) {
            try await BackupService(stack: target, databaseURL: URL(fileURLWithPath: ":memory:"))
                .importArchive(try BackupService.encodeArchive(archive))
        }
        #expect(try await target.tasks.count(matching: TaskQuery()) == 0)
        #expect(try await target.templates.all(includeInactive: true).isEmpty)
        #expect(try await target.notes.notes(day: EpochDay(1)).isEmpty)
    }

    @Test("Archives from a newer version are rejected")
    func newerArchiveRejected() async throws {
        let archive = BackupService.Archive(
            version: BackupService.archiveVersion + 1, exportedAt: Date(), categories: [], tasks: [],
            sessions: [], events: [], notes: [], plans: [], templates: []
        )
        let target = try await DatabaseStack.inMemory()
        await #expect(throws: DomainError.self) {
            try await BackupService(stack: target, databaseURL: URL(fileURLWithPath: ":memory:"))
                .importArchive(try BackupService.encodeArchive(archive))
        }
    }

    @Test("Version 1 archives with ISO 8601 dates and no newer sections still import")
    func versionOneArchive() async throws {
        let json = """
        {"version":1,"exportedAt":"2026-01-01T00:00:00Z","categories":[],"tasks":[],
         "sessions":[],"events":[],"notes":[],"plans":[],"templates":[]}
        """
        let archive = try BackupService.decodeArchive(Data(json.utf8))
        #expect(archive.exportedAt == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(archive.reminders.isEmpty && archive.settings == nil)
        let target = try await DatabaseStack.inMemory()
        try await BackupService(stack: target, databaseURL: URL(fileURLWithPath: ":memory:"))
            .importArchive(Data(json.utf8))
    }
}

@Suite("Trash storage")
struct TrashStorageTests {
    @Test("deleted_at round-trips and the trash filter selects the right rows")
    func trashFilter() async throws {
        let stack = try await DatabaseStack.inMemory()
        let live = WorkTask(title: "Live")
        let trashed = WorkTask(title: "Trashed", deletedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try await stack.tasks.save([live, trashed])

        #expect(try await stack.tasks.tasks(matching: TaskQuery()).map(\.id) == [live.id])
        #expect(try await stack.tasks.tasks(matching: .trashed()).map(\.id) == [trashed.id])
        #expect(try await stack.tasks.tasks(matching: TaskQuery(trash: .included)).count == 2)
        #expect(try await stack.tasks.count(matching: .trashed()) == 1)
        // Looking a task up by id still finds it, so it can be restored.
        #expect(try await stack.tasks.task(id: trashed.id)?.deletedAt == trashed.deletedAt)
    }

    @Test("Migration v4 adds the trash column to an existing database")
    func migrationAddsColumn() async throws {
        #expect(Migrator().latestVersion >= 4)
        let database = try SQLiteDatabase(path: ":memory:")
        _ = try await Migrator().migrate(database)
        let columns = try await database.query("PRAGMA table_info(tasks);").compactMap { $0.string("name") }
        #expect(columns.contains("deleted_at"))
    }
}

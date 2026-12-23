import Foundation
import os
import Domain

/// Owns the database file, applies migrations, seeds first-run data and vends
/// the repositories. This is the only type the composition root needs to know.
public final class DatabaseStack: Sendable {
    private static let logger = Logger(subsystem: "com.kynora.app", category: "database")

    public let database: SQLiteDatabase
    public let tasks: TaskStore
    public let categories: CategoryStore
    public let sessions: SessionStore
    public let events: EventStore
    public let notes: NoteStore
    public let plans: PlanStore
    public let templates: TemplateStore
    public let reminders: ReminderStore
    public let attachments: AttachmentStore
    public let settings: SettingsStore
    public let calendarInbox: CalendarInboxStore
    public let checklists: ChecklistStore
    public let habits: HabitStore
    public let projects: ProjectStore
    public let captures: ScreenCaptureStore
    public let writer: PersistenceWriter

    private init(database: SQLiteDatabase) {
        self.database = database
        self.tasks = TaskStore(database: database)
        self.categories = CategoryStore(database: database)
        self.sessions = SessionStore(database: database)
        self.events = EventStore(database: database)
        self.notes = NoteStore(database: database)
        self.plans = PlanStore(database: database)
        self.templates = TemplateStore(database: database)
        self.reminders = ReminderStore(database: database)
        self.attachments = AttachmentStore(database: database)
        self.settings = SettingsStore(database: database)
        self.calendarInbox = CalendarInboxStore(database: database)
        self.checklists = ChecklistStore(database: database)
        self.habits = HabitStore(database: database)
        self.projects = ProjectStore(database: database)
        self.captures = ScreenCaptureStore(database: database)
        self.writer = PersistenceWriter(database: database)
    }

    /// Opens (creating if needed) the database at `url`, migrates it to the
    /// latest schema version and seeds default categories on first run.
    public static func open(at url: URL, seedDefaults: Bool = true) async throws -> DatabaseStack {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let database = try SQLiteDatabase(path: url.path)
        let version = try await Migrator().migrate(database)
        logger.info("Database ready at schema version \(version)")

        let stack = DatabaseStack(database: database)
        if seedDefaults, try await stack.categories.all(includeArchived: true).isEmpty {
            for category in TaskCategory.defaults() {
                try await stack.categories.save(category)
            }
            logger.info("Seeded default categories")
        }
        return stack
    }

    /// In-memory stack for tests and previews.
    public static func inMemory() async throws -> DatabaseStack {
        let database = try SQLiteDatabase(path: ":memory:")
        _ = try await Migrator().migrate(database)
        let stack = DatabaseStack(database: database)
        for category in TaskCategory.defaults() {
            try await stack.categories.save(category)
        }
        return stack
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Kynora/kynora.sqlite")
    }

    public func close() async {
        await database.close()
    }
}

/// Atomic multi-entity write (the Unit of Work behind `PersistenceWriting`).
///
/// Status changes touch the task, its timeline and often a work session. They
/// are persisted together so the activity history can never disagree with the
/// task it describes.
public struct PersistenceWriter: PersistenceWriting {
    private let database: SQLiteDatabase

    init(database: SQLiteDatabase) {
        self.database = database
    }

    public func commit(_ changes: ChangeSet) async throws {
        var statements: [Statement] = []
        statements.append(contentsOf: try changes.templates.map(TemplateStore.upsert))
        // Before the tasks that refer to them.
        statements += try changes.projects.map(ProjectStore.upsertStatement)
        statements.append(contentsOf: try changes.tasks.map(TaskStore.upsert))
        statements.append(contentsOf: changes.events.map(EventStore.insert))
        statements.append(contentsOf: changes.sessions.map(SessionStore.upsert))
        statements.append(contentsOf: changes.notes.map(NoteStore.upsert))
        statements.append(contentsOf: changes.plans.map(PlanStore.upsert))
        statements.append(contentsOf: changes.clearRemindersFor.map {
            Statement(
                "DELETE FROM reminders WHERE task_id = ? AND delivered_at IS NULL;",
                [.text($0.rawValue)]
            )
        })
        statements.append(contentsOf: changes.reminders.map(ReminderStore.upsert))
        statements.append(contentsOf: changes.deletedTaskIDs.map {
            Statement("DELETE FROM tasks WHERE id = ?;", [.text($0.rawValue)])
        })
        func delete<Subject>(_ ids: [Identifier<Subject>], from table: String) {
            statements += ids.map { Statement("DELETE FROM \(table) WHERE id = ?;", [.text($0.rawValue)]) }
        }
        statements += try changes.checklist.map(ChecklistStore.upsertStatement)
        delete(changes.deletedChecklistIDs, from: ChecklistStore.table)
        statements += try changes.habits.map(HabitStore.upsertStatement)
        statements += try changes.habitChecks.map(HabitCheckTable.upsertStatement)
        statements += changes.removedHabitChecks.map {
            Statement("DELETE FROM habit_checks WHERE habit_id = ? AND day = ?;", [.text($0.habitID.rawValue), .day($0.day)])
        }
        delete(changes.deletedHabitIDs, from: HabitStore.table)
        delete(changes.deletedProjectIDs, from: ProjectStore.table)
        statements += try changes.captures.map(ScreenCaptureStore.upsertStatement)
        let checks = changes.preconditions.map(Self.check)
        try await database.executeBatch(statements, verifying: checks)
    }

    /// Translates a domain precondition into a count that must stay within bounds.
    private static func check(_ precondition: WritePrecondition) -> TransactionCheck {
        switch precondition {
        case let .openSessionsAtMost(limit):
            TransactionCheck(
                sql: "SELECT COUNT(*) AS value FROM work_sessions WHERE ended_at IS NULL;",
                parameters: [],
                maximum: limit,
                failure: PreconditionFailed(precondition)
            )
        case let .singleOpenSession(taskID):
            TransactionCheck(
                sql: "SELECT COUNT(*) AS value FROM work_sessions WHERE ended_at IS NULL AND task_id = ?;",
                parameters: [.text(taskID.rawValue)],
                maximum: 1,
                failure: PreconditionFailed(precondition)
            )
        }
    }
}

/// A count evaluated inside a write transaction; the transaction is rolled
/// back with `failure` when the count exceeds `maximum`.
struct TransactionCheck: Sendable {
    let sql: String
    let parameters: [SQLValue]
    let maximum: Int
    let failure: PreconditionFailed
}

extension SQLiteDatabase {
    /// Like `executeBatch(_:)`, but also verifies `checks` after the writes and
    /// before `COMMIT`. Runs synchronously on the actor, so no other database
    /// call can interleave between the checks and the writes.
    func executeBatch(_ statements: [Statement], verifying checks: [TransactionCheck]) throws {
        guard !checks.isEmpty else {
            try executeBatch(statements)
            return
        }
        try execute("BEGIN IMMEDIATE;")
        do {
            for statement in statements {
                try execute(statement.sql, statement.parameters)
            }
            for check in checks {
                let count = try scalarInt(check.sql, check.parameters)
                if count > check.maximum { throw check.failure }
            }
            try execute("COMMIT;")
        } catch {
            _ = try? execute("ROLLBACK;")
            throw error
        }
    }
}

import Foundation
import Domain

public struct ReminderStore: ReminderRepository {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func pending(before: Date) async throws -> [Reminder] {
        try await Self.fetch(
            database,
            "WHERE delivered_at IS NULL AND fire_at <= ? ORDER BY fire_at",
            [.date(before)]
        )
    }

    public func reminders(taskID: TaskID) async throws -> [Reminder] {
        try await Self.fetch(database, "WHERE task_id = ? ORDER BY fire_at", [.text(taskID.rawValue)])
    }

    public func reminders(taskIDs: [TaskID]) async throws -> [Reminder] {
        try await Self.fetch(database, where: "task_id", in: taskIDs.map(\.rawValue), orderBy: "fire_at")
            .sorted { $0.fireAt < $1.fireAt }
    }

    public func save(_ reminder: Reminder) async throws {
        try await database.executeBatch([Self.upsert(reminder)])
    }

    public func deleteReminders(taskID: TaskID) async throws {
        try await database.executeBatch([
            Statement(
                "DELETE FROM reminders WHERE task_id = ? AND delivered_at IS NULL;",
                [.text(taskID.rawValue)]
            ),
        ])
    }

    public func markDelivered(id: ReminderID, at: Date) async throws {
        try await database.executeBatch([
            Statement(
                "UPDATE reminders SET delivered_at = ? WHERE id = ?;",
                [.date(at), .text(id.rawValue)]
            ),
        ])
    }

    static func upsert(_ reminder: Reminder) -> Statement {
        Statement(upsertSQL, values(reminder))
    }

    static func map(_ row: Row) throws -> Reminder { try decode(row) }
}

extension ReminderStore: TableMapping {
    static let table = "reminders"
    static let columns = ["id", "task_id", "fire_at", "kind", "delivered_at"]
    static let updatedColumns = ["fire_at", "delivered_at"]

    static func values(_ reminder: Reminder) -> [SQLValue] {
        [
            .text(reminder.id.rawValue),
            .text(reminder.taskID?.rawValue),
            .date(reminder.fireAt),
            .text(reminder.kind.rawValue),
            .date(reminder.deliveredAt),
        ]
    }

    static func decode(_ row: Row) throws -> Reminder {
        Reminder(
            id: try row.identifier("id", in: "reminder"),
            taskID: row.identifier("task_id"),
            fireAt: row.date("fire_at") ?? Date(),
            kind: row.value("kind", default: .custom),
            deliveredAt: row.date("delivered_at")
        )
    }
}

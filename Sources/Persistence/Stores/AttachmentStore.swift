import Foundation
import Domain

public struct AttachmentStore: AttachmentRepository {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func attachments(taskID: TaskID) async throws -> [TaskAttachment] {
        try await Self.fetch(database, "WHERE task_id = ? ORDER BY created_at", [.text(taskID.rawValue)])
    }

    public func attachments(taskIDs: [TaskID]) async throws -> [TaskAttachment] {
        try await Self.fetch(database, where: "task_id", in: taskIDs.map(\.rawValue), orderBy: "created_at")
            .sorted { $0.createdAt < $1.createdAt }
    }

    public func save(_ attachment: TaskAttachment) async throws {
        try await database.executeBatch([Self.upsert(attachment)])
    }

    public func delete(id: AttachmentID) async throws {
        try await database.executeBatch([
            Statement("DELETE FROM attachments WHERE id = ?;", [.text(id.rawValue)]),
        ])
    }

    static func upsert(_ attachment: TaskAttachment) -> Statement {
        Statement(upsertSQL, values(attachment))
    }

    static func map(_ row: Row) throws -> TaskAttachment { try decode(row) }
}

extension AttachmentStore: TableMapping {
    static let table = "attachments"
    static let columns = ["id", "task_id", "kind", "display_name", "stored_name", "byte_size", "created_at"]
    static let updatedColumns = ["display_name"]

    static func values(_ attachment: TaskAttachment) -> [SQLValue] {
        [
            .text(attachment.id.rawValue),
            .text(attachment.taskID.rawValue),
            .text(attachment.kind.rawValue),
            .text(attachment.displayName),
            .text(attachment.storedName),
            .int(attachment.byteSize),
            .date(attachment.createdAt),
        ]
    }

    static func decode(_ row: Row) throws -> TaskAttachment {
        TaskAttachment(
            id: try row.identifier("id", in: "attachment"),
            taskID: try row.identifier("task_id", in: "attachment"),
            kind: row.value("kind", default: .file),
            displayName: row.string("display_name") ?? "Attachment",
            storedName: try row.requireString("stored_name", in: "attachment"),
            byteSize: row.int("byte_size") ?? 0,
            createdAt: row.date("created_at") ?? Date()
        )
    }
}

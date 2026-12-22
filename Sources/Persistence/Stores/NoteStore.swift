import Foundation
import Domain

public struct NoteStore: NoteRepository {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func notes(taskID: TaskID) async throws -> [Note] {
        try await Self.fetch(database, "WHERE task_id = ? ORDER BY created_at", [.text(taskID.rawValue)])
    }

    public func notes(taskIDs: [TaskID]) async throws -> [Note] {
        try await Self.fetch(database, where: "task_id", in: taskIDs.map(\.rawValue), orderBy: "created_at")
            .sorted { $0.createdAt < $1.createdAt }
    }

    public func notes(day: EpochDay) async throws -> [Note] {
        try await Self.fetch(database, "WHERE day = ?\(Self.liveTasksOnly) ORDER BY created_at", [.int(day.value)])
    }

    public func notes(in range: ClosedRange<Int>) async throws -> [Note] {
        try await Self.fetch(
            database,
            "WHERE day BETWEEN ? AND ?\(Self.liveTasksOnly) ORDER BY day, created_at",
            [.int(range.lowerBound), .int(range.upperBound)]
        )
    }

    /// Case-insensitive substring search. `%` and `_` in `text` match
    /// literally rather than acting as wildcards.
    public func search(_ text: String, limit: Int) async throws -> [Note] {
        try await Self.fetch(
            database,
            "WHERE body LIKE ? ESCAPE '\\' COLLATE NOCASE\(Self.liveTasksOnly) ORDER BY created_at DESC LIMIT ?",
            [.text(LikePattern.contains(text)), .int(limit)]
        )
    }

    public func save(_ note: Note) async throws {
        try await database.executeBatch([Self.upsert(note)])
    }

    public func delete(id: NoteID) async throws {
        try await database.executeBatch([Statement("DELETE FROM notes WHERE id = ?;", [.text(id.rawValue)])])
    }

    static func upsert(_ note: Note) -> Statement {
        Statement(upsertSQL, values(note))
    }

    static func map(_ row: Row) throws -> Note { try decode(row) }
}

extension NoteStore: TableMapping {
    static let table = "notes"
    static let columns = ["id", "task_id", "day", "kind", "body", "created_at"]
    static let updatedColumns = ["body", "kind", "day"]

    static func values(_ note: Note) -> [SQLValue] {
        [
            .text(note.id.rawValue),
            .text(note.taskID?.rawValue),
            .int(note.day.value),
            .text(note.kind.rawValue),
            .text(note.body),
            .date(note.createdAt),
        ]
    }

    static func decode(_ row: Row) throws -> Note {
        Note(
            id: try row.identifier("id", in: "note"),
            taskID: row.identifier("task_id"),
            day: row.day("day") ?? EpochDay(0),
            kind: row.value("kind", default: .standalone),
            body: row.string("body") ?? "",
            createdAt: row.date("created_at") ?? Date()
        )
    }
}

import Foundation
import Domain

public struct SessionStore: WorkSessionRepository {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func sessions(taskID: TaskID) async throws -> [WorkSession] {
        try await Self.fetch(database, "WHERE task_id = ? ORDER BY started_at", [.text(taskID.rawValue)])
    }

    public func sessions(taskIDs: [TaskID]) async throws -> [WorkSession] {
        try await Self.fetch(database, where: "task_id", in: taskIDs.map(\.rawValue), orderBy: "started_at")
            .sorted { $0.startedAt < $1.startedAt }
    }

    /// Sessions that touch the range at all, including one that started before
    /// it and is still running — a task started yesterday evening still counts
    /// towards today's actual time.
    public func sessions(in range: ClosedRange<Date>) async throws -> [WorkSession] {
        try await Self.fetch(
            database,
            "WHERE started_at <= ? AND (ended_at IS NULL OR ended_at >= ?)\(Self.liveTasksOnly) ORDER BY started_at",
            [.date(range.upperBound), .date(range.lowerBound)]
        )
    }

    public func runningSession() async throws -> WorkSession? {
        try await Self.fetchFirst(database, "WHERE ended_at IS NULL ORDER BY started_at DESC LIMIT 1")
    }

    public func runningSessions() async throws -> [WorkSession] {
        try await Self.fetch(database, "WHERE ended_at IS NULL ORDER BY started_at")
    }

    public func save(_ session: WorkSession) async throws {
        try await database.executeBatch([Self.upsert(session)])
    }

    public func delete(id: SessionID) async throws {
        try await database.executeBatch([
            Statement("DELETE FROM work_sessions WHERE id = ?;", [.text(id.rawValue)]),
        ])
    }

    static func upsert(_ session: WorkSession) -> Statement {
        Statement(upsertSQL, values(session))
    }

    static func map(_ row: Row) throws -> WorkSession { try decode(row) }
}

extension SessionStore: TableMapping {
    static let table = "work_sessions"
    static let columns = ["id", "task_id", "started_at", "ended_at", "note"]
    static let updatedColumns = ["ended_at", "note"]

    static func values(_ session: WorkSession) -> [SQLValue] {
        [
            .text(session.id.rawValue),
            .text(session.taskID.rawValue),
            .date(session.startedAt),
            .date(session.endedAt),
            .text(session.note),
        ]
    }

    static func decode(_ row: Row) throws -> WorkSession {
        WorkSession(
            id: try row.identifier("id", in: "session"),
            taskID: try row.identifier("task_id", in: "session"),
            startedAt: row.date("started_at") ?? Date(),
            endedAt: row.date("ended_at"),
            note: row.string("note")
        )
    }
}

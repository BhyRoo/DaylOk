import Foundation
import Domain

/// Append-only store for the activity timeline. It exposes no delete or update
/// operation by design — history is never rewritten.
public struct EventStore: TaskEventRepository {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func events(taskID: TaskID) async throws -> [TaskEvent] {
        try await Self.fetch(database, "WHERE task_id = ? ORDER BY at", [.text(taskID.rawValue)])
    }

    public func events(taskIDs: [TaskID]) async throws -> [TaskEvent] {
        try await Self.fetch(database, where: "task_id", in: taskIDs.map(\.rawValue), orderBy: "at")
            .sorted { $0.at < $1.at }
    }

    public func events(in range: ClosedRange<Date>) async throws -> [TaskEvent] {
        try await Self.fetch(
            database,
            "WHERE at BETWEEN ? AND ?\(Self.liveTasksOnly) ORDER BY at",
            [.date(range.lowerBound), .date(range.upperBound)]
        )
    }

    public func append(_ event: TaskEvent) async throws {
        try await database.executeBatch([Self.insert(event)])
    }

    /// Insert-only: re-appending an event with a known id is a no-op.
    static func insert(_ event: TaskEvent) -> Statement {
        Statement(upsertSQL, values(event))
    }

    static func map(_ row: Row) throws -> TaskEvent { try decode(row) }
}

extension EventStore: TableMapping {
    static let table = "task_events"
    static let columns = ["id", "task_id", "kind", "at", "from_status", "to_status", "detail"]
    /// Empty: events are immutable, so upserts become `INSERT OR IGNORE`.
    static let updatedColumns: [String] = []

    static func values(_ event: TaskEvent) -> [SQLValue] {
        [
            .text(event.id.rawValue),
            .text(event.taskID.rawValue),
            .text(event.kind.rawValue),
            .date(event.at),
            .text(event.fromStatus?.rawValue),
            .text(event.toStatus?.rawValue),
            .text(event.detail),
        ]
    }

    static func decode(_ row: Row) throws -> TaskEvent {
        TaskEvent(
            id: try row.identifier("id", in: "event"),
            taskID: try row.identifier("task_id", in: "event"),
            kind: row.value("kind", default: .statusChanged),
            at: row.date("at") ?? Date(),
            fromStatus: row.value("from_status", as: TaskStatus.self),
            toStatus: row.value("to_status", as: TaskStatus.self),
            detail: row.string("detail")
        )
    }
}

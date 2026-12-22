import Foundation
import os
import Domain

/// Describes how one domain type maps onto one table.
///
/// Each store declares its table, column list and the two conversions
/// (`values` for writing, `decode` for reading). The SQL for upserts and the
/// select list are generated here, once, instead of being hand-written — and
/// kept in sync with the column list — in every store.
protocol TableMapping {
    associatedtype Entity: Sendable

    static var table: String { get }
    /// Every column, in the order `values(_:)` returns them.
    static var columns: [String] { get }
    /// The column (or comma-separated columns) identifying a row for upserts.
    static var conflictTarget: String { get }
    /// Columns overwritten when the row already exists. Empty means
    /// insert-only: an existing row is left untouched (`INSERT OR IGNORE`).
    static var updatedColumns: [String] { get }

    static func values(_ entity: Entity) throws -> [SQLValue]
    static func decode(_ row: Row) throws -> Entity
}

extension TableMapping {
    static var conflictTarget: String { "id" }

    static var selectList: String { columns.joined(separator: ", ") }

    static var upsertSQL: String {
        let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ",")
        guard !updatedColumns.isEmpty else {
            return "INSERT OR IGNORE INTO \(table) (\(selectList)) VALUES (\(placeholders));"
        }
        let assignments = updatedColumns.map { "\($0) = excluded.\($0)" }.joined(separator: ", ")
        return """
        INSERT INTO \(table) (\(selectList)) VALUES (\(placeholders))
        ON CONFLICT(\(conflictTarget)) DO UPDATE SET \(assignments);
        """
    }

    static func upsertStatement(_ entity: Entity) throws -> Statement {
        Statement(upsertSQL, try values(entity))
    }

    /// `SELECT <columns> FROM <table> <clause>;` decoded into entities. Any
    /// row that fails to decode fails the whole read.
    static func fetch(
        _ database: SQLiteDatabase,
        _ clause: String = "",
        _ parameters: [SQLValue] = []
    ) async throws -> [Entity] {
        try await database.query("SELECT \(selectList) FROM \(table) \(clause);", parameters).map(decode)
    }

    static func fetchFirst(
        _ database: SQLiteDatabase,
        _ clause: String,
        _ parameters: [SQLValue] = []
    ) async throws -> Entity? {
        try await fetch(database, clause, parameters).first
    }

    /// Like `fetch`, but a row that fails to decode is logged and skipped so
    /// one corrupt record cannot hide every other one.
    static func fetchSkippingInvalid(
        _ database: SQLiteDatabase,
        _ clause: String = "",
        _ parameters: [SQLValue] = [],
        logger: Logger
    ) async throws -> [Entity] {
        let rows = try await database.query("SELECT \(selectList) FROM \(table) \(clause);", parameters)
        return rows.compactMap { row in
            do {
                return try decode(row)
            } catch {
                let id = row.string("id") ?? "?"
                logger.error("Skipping unreadable \(table, privacy: .public) row \(id, privacy: .public): \(String(describing: error), privacy: .public)")
                return nil
            }
        }
    }

    /// Rows whose `column` is one of `keys`, chunked to stay well below
    /// SQLite's bound-parameter limit. `orderBy` applies within each chunk;
    /// callers that need a global order sort the result.
    static func fetch(
        _ database: SQLiteDatabase,
        where column: String,
        in keys: [String],
        orderBy: String
    ) async throws -> [Entity] {
        var result: [Entity] = []
        for chunk in Set(keys).sorted().chunked(into: 500) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            result += try await fetch(
                database,
                "WHERE \(column) IN (\(placeholders)) ORDER BY \(orderBy)",
                chunk.map { SQLValue.text($0) }
            )
        }
        return result
    }
}

extension Row {
    /// Decodes this row with the given mapping.
    func decode<Mapping: TableMapping>(_ mapping: Mapping.Type) throws -> Mapping.Entity {
        try Mapping.decode(self)
    }
}

extension Array {
    func chunked(into size: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: count, by: size).map { self[$0..<Swift.min($0 + size, count)] }
    }
}

extension TableMapping {
    /// Extra `WHERE` condition for tables with a `task_id` column: leaves out
    /// rows that belong to a task in the Trash, so reports, the day timeline
    /// and searches only see live work. Rows with no task are kept.
    static var liveTasksOnly: String {
        " AND (task_id IS NULL OR task_id NOT IN (SELECT id FROM tasks WHERE deleted_at IS NOT NULL))"
    }
}

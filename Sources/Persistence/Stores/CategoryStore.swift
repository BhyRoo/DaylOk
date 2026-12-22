import Foundation
import Domain

public struct CategoryStore: CategoryRepository {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func all(includeArchived: Bool) async throws -> [TaskCategory] {
        let clause = includeArchived ? "" : "WHERE is_archived = 0"
        return try await Self.fetch(database, "\(clause) ORDER BY sort_order, name COLLATE NOCASE")
    }

    public func category(id: CategoryID) async throws -> TaskCategory? {
        try await Self.fetchFirst(database, "WHERE id = ?", [.text(id.rawValue)])
    }

    public func save(_ category: TaskCategory) async throws {
        try await database.executeBatch([Self.upsert(category)])
    }

    /// Removing a category must never remove history. Tasks keep a readable
    /// snapshot of the name and simply become uncategorised.
    public func delete(id: CategoryID) async throws {
        guard let category = try await self.category(id: id) else { return }
        try await database.executeBatch([
            Statement(
                """
                UPDATE tasks SET category_name_snapshot = COALESCE(category_name_snapshot, ?),
                                 category_id = NULL,
                                 updated_at = updated_at
                WHERE category_id = ?;
                """,
                [.text(category.name), .text(id.rawValue)]
            ),
            Statement(
                "UPDATE recurrence_templates SET category_id = NULL WHERE category_id = ?;",
                [.text(id.rawValue)]
            ),
            Statement("DELETE FROM categories WHERE id = ?;", [.text(id.rawValue)]),
        ])
    }

    public func merge(source: CategoryID, into destination: CategoryID) async throws {
        guard source != destination else { return }
        guard let target = try await category(id: destination) else {
            throw DomainError.notFound(entity: "Category", id: destination.rawValue)
        }
        try await database.executeBatch([
            Statement(
                "UPDATE tasks SET category_id = ?, category_name_snapshot = ? WHERE category_id = ?;",
                [.text(destination.rawValue), .text(target.name), .text(source.rawValue)]
            ),
            Statement(
                "UPDATE recurrence_templates SET category_id = ? WHERE category_id = ?;",
                [.text(destination.rawValue), .text(source.rawValue)]
            ),
            Statement("DELETE FROM categories WHERE id = ?;", [.text(source.rawValue)]),
        ])
    }

    static func upsert(_ category: TaskCategory) -> Statement {
        Statement(upsertSQL, values(category))
    }

    static func map(_ row: Row) throws -> TaskCategory { try decode(row) }
}

extension CategoryStore: TableMapping {
    static let table = "categories"
    static let columns = ["id", "name", "color_hex", "symbol", "sort_order", "is_archived", "created_at"]
    static let updatedColumns = ["name", "color_hex", "symbol", "sort_order", "is_archived"]

    static func values(_ category: TaskCategory) -> [SQLValue] {
        [
            .text(category.id.rawValue),
            .text(category.name),
            .text(category.colorHex),
            .text(category.symbolName),
            .int(category.sortOrder),
            .bool(category.isArchived),
            .date(category.createdAt),
        ]
    }

    static func decode(_ row: Row) throws -> TaskCategory {
        TaskCategory(
            id: try row.identifier("id", in: "category"),
            name: try row.requireString("name", in: "category"),
            colorHex: row.string("color_hex") ?? "#8E8E93",
            symbolName: row.string("symbol") ?? "folder",
            sortOrder: row.int("sort_order") ?? 0,
            isArchived: row.bool("is_archived"),
            createdAt: row.date("created_at") ?? Date()
        )
    }
}

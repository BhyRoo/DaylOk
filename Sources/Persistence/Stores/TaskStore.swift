import Foundation
import Domain

/// SQLite-backed `TaskRepository`.
///
/// Row mapping lives here and nowhere else, so a schema change touches exactly
/// one file per aggregate.
public struct TaskStore: TaskRepository {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func task(id: TaskID) async throws -> WorkTask? {
        try await Self.fetchFirst(database, "WHERE id = ?", [.text(id.rawValue)])
    }

    public func tasks(ids: [TaskID]) async throws -> [WorkTask] {
        let found = try await Self.fetch(database, where: "id", in: ids.map(\.rawValue), orderBy: "id")
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<TaskID>()
        return ids.compactMap { id in seen.insert(id).inserted ? byID[id] : nil }
    }

    public func tasks(matching query: TaskQuery) async throws -> [WorkTask] {
        let built = Self.build(query)
        return try await Self.fetch(
            database,
            "\(built.whereClause) \(built.orderClause) \(built.limitClause)",
            built.parameters
        )
    }

    public func count(matching query: TaskQuery) async throws -> Int {
        let built = Self.build(query)
        return try await database.scalarInt(
            "SELECT COUNT(*) FROM tasks \(built.whereClause);",
            built.parameters
        )
    }

    public func save(_ task: WorkTask) async throws {
        try await database.executeBatch([try Self.upsert(task)])
    }

    public func save(_ tasks: [WorkTask]) async throws {
        guard !tasks.isEmpty else { return }
        try await database.executeBatch(try tasks.map(Self.upsert))
    }

    public func delete(id: TaskID) async throws {
        try await database.executeBatch([Statement("DELETE FROM tasks WHERE id = ?;", [.text(id.rawValue)])])
    }

    public func occurrenceKeys(templateID: TemplateID) async throws -> Set<String> {
        let rows = try await database.query(
            "SELECT occurrence_key FROM tasks WHERE template_id = ? AND occurrence_key IS NOT NULL;",
            [.text(templateID.rawValue)]
        )
        return Set(rows.compactMap { $0.string("occurrence_key") })
    }

    // MARK: - Mapping

    /// Throws when the recurrence rule cannot be encoded, rather than quietly
    /// persisting the task as non-recurring.
    static func upsert(_ task: WorkTask) throws -> Statement {
        try upsertStatement(task)
    }

    static func map(_ row: Row) throws -> WorkTask { try decode(row) }

    // MARK: - Query building

    struct BuiltQuery {
        let whereClause: String
        let orderClause: String
        let limitClause: String
        let parameters: [SQLValue]
    }

    static func build(_ query: TaskQuery) -> BuiltQuery {
        var conditions: [String] = []
        var parameters: [SQLValue] = []

        switch query.trash {
        case .excluded: conditions.append("deleted_at IS NULL")
        case .only: conditions.append("deleted_at IS NOT NULL")
        case .included: break
        }
        if let statuses = query.statuses, !statuses.isEmpty {
            let placeholders = statuses.map { _ in "?" }.joined(separator: ",")
            conditions.append("status IN (\(placeholders))")
            parameters.append(contentsOf: statuses.map { SQLValue.text($0.rawValue) })
        }
        if let categoryIDs = query.categoryIDs, !categoryIDs.isEmpty {
            let placeholders = categoryIDs.map { _ in "?" }.joined(separator: ",")
            conditions.append("category_id IN (\(placeholders))")
            parameters.append(contentsOf: categoryIDs.map { SQLValue.text($0.rawValue) })
        }
        if let priorities = query.priorities, !priorities.isEmpty {
            let placeholders = priorities.map { _ in "?" }.joined(separator: ",")
            conditions.append("priority IN (\(placeholders))")
            parameters.append(contentsOf: priorities.map { SQLValue.int($0.rawValue) })
        }
        if let range = query.plannedDayRange {
            conditions.append("planned_day BETWEEN ? AND ?")
            parameters.append(.int(range.lowerBound))
            parameters.append(.int(range.upperBound))
        }
        if query.unplannedOnly {
            conditions.append("planned_day IS NULL")
        }
        if let eventIDs = query.calendarEventIDs {
            // An empty set matches nothing.
            guard !eventIDs.isEmpty else {
                return BuiltQuery(whereClause: "WHERE 0", orderClause: "", limitClause: "", parameters: [])
            }
            let placeholders = eventIDs.map { _ in "?" }.joined(separator: ",")
            conditions.append("calendar_event_id IN (\(placeholders))")
            parameters.append(contentsOf: eventIDs.sorted().map { SQLValue.text($0) })
        }
        if let projectID = query.projectID {
            conditions.append("project_id = ?")
            parameters.append(.text(projectID.rawValue))
        }
        if let templateID = query.templateID {
            conditions.append("template_id = ?")
            parameters.append(.text(templateID.rawValue))
        }
        if let search = query.searchText?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            // Escaped so `%` / `_` typed by the user match literally.
            conditions.append(
                "(title LIKE ? ESCAPE '\\' COLLATE NOCASE OR details LIKE ? ESCAPE '\\' COLLATE NOCASE)"
            )
            let pattern = LikePattern.contains(search)
            parameters.append(.text(pattern))
            parameters.append(.text(pattern))
        }

        let column: String = switch query.sort {
        case .planOrder: "plan_order"
        case .priority: "priority"
        case .dueDate: "due_at"
        case .createdAt: "created_at"
        case .updatedAt: "updated_at"
        case .deletedAt: "deleted_at"
        }
        let direction = query.ascending ? "ASC" : "DESC"

        return BuiltQuery(
            whereClause: conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND "),
            // NULLs last keeps undated work from crowding the top of a date sort.
            orderClause: "ORDER BY \(column) IS NULL, \(column) \(direction), created_at DESC",
            limitClause: query.limit.map { "LIMIT \($0)" } ?? "",
            parameters: parameters
        )
    }
}

extension TaskStore: TableMapping {
    static let table = "tasks"
    static let columns = [
        "id", "title", "details", "category_id", "category_name_snapshot", "priority", "status",
        "planned_day", "scheduled_start_minutes", "due_at", "estimated_minutes", "completion_percent",
        "recurrence_rule", "template_id", "occurrence_key", "plan_order", "carried_over_count",
        "delay_reason", "created_at", "updated_at", "completed_at", "cancelled_at", "deleted_at",
        "calendar_event_id", "points", "project_id",
    ]
    /// Everything except the identity and the creation time.
    static let updatedColumns = columns.filter { $0 != "id" && $0 != "created_at" }

    static func values(_ task: WorkTask) throws -> [SQLValue] {
        [
            .text(task.id.rawValue),
            .text(task.title),
            .text(task.details),
            .text(task.categoryID?.rawValue),
            .text(task.categoryNameSnapshot),
            .int(task.priority.rawValue),
            .text(task.status.rawValue),
            .day(task.plannedDay),
            .int(task.scheduledStartMinutes),
            .date(task.dueAt),
            .int(task.estimatedMinutes),
            .int(task.completionPercent),
            .text(try task.recurrence.map { try JSONCoding.encode($0) }),
            .text(task.templateID?.rawValue),
            .text(task.occurrenceKey),
            .int(task.planOrder),
            .int(task.carriedOverCount),
            .text(task.delayReason),
            .date(task.createdAt),
            .date(task.updatedAt),
            .date(task.completedAt),
            .date(task.cancelledAt),
            .date(task.deletedAt),
            .text(task.calendarEventID),
            .int(task.points),
            .text(task.projectID?.rawValue),
        ]
    }

    static func decode(_ row: Row) throws -> WorkTask {
        WorkTask(
            id: try row.identifier("id", in: "task"),
            title: try row.requireString("title", in: "task"),
            details: row.string("details") ?? "",
            categoryID: row.identifier("category_id"),
            categoryNameSnapshot: row.string("category_name_snapshot"),
            priority: row.value("priority", default: .medium),
            status: row.value("status", default: .backlog),
            plannedDay: row.day("planned_day"),
            scheduledStartMinutes: row.int("scheduled_start_minutes"),
            dueAt: row.date("due_at"),
            estimatedMinutes: row.int("estimated_minutes"),
            completionPercent: row.int("completion_percent") ?? 0,
            recurrence: JSONCoding.decode(RecurrenceRule.self, from: row.string("recurrence_rule")),
            templateID: row.identifier("template_id"),
            occurrenceKey: row.string("occurrence_key"),
            planOrder: row.int("plan_order") ?? 0,
            carriedOverCount: row.int("carried_over_count") ?? 0,
            delayReason: row.string("delay_reason"),
            createdAt: row.date("created_at") ?? Date(),
            updatedAt: row.date("updated_at") ?? Date(),
            completedAt: row.date("completed_at"),
            cancelledAt: row.date("cancelled_at"),
            deletedAt: row.date("deleted_at"),
            calendarEventID: row.string("calendar_event_id"),
            points: row.int("points"),
            projectID: row.identifier("project_id")
        )
    }
}

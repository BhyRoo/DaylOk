import Foundation
import os
import Domain

public struct TemplateStore: TemplateRepository {
    private static let logger = Logger(subsystem: "com.daylok.app", category: "templates")
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func all(includeInactive: Bool) async throws -> [RecurrenceTemplate] {
        let clause = includeInactive ? "" : "WHERE is_active = 1"
        // A template whose rule no longer decodes is logged and skipped rather
        // than failing every recurring feature.
        return try await Self.fetchSkippingInvalid(
            database, "\(clause) ORDER BY created_at DESC", logger: Self.logger
        )
    }

    public func template(id: TemplateID) async throws -> RecurrenceTemplate? {
        try await Self.fetchSkippingInvalid(
            database, "WHERE id = ?", [.text(id.rawValue)], logger: Self.logger
        ).first
    }

    public func save(_ template: RecurrenceTemplate) async throws {
        try await database.executeBatch([try Self.upsert(template)])
    }

    /// Deleting a template leaves every occurrence it already generated intact —
    /// those are real, executed work.
    public func delete(id: TemplateID) async throws {
        try await database.executeBatch([
            Statement("DELETE FROM recurrence_templates WHERE id = ?;", [.text(id.rawValue)]),
        ])
    }

    public func decisions() async throws -> [String: RecommendationDecision] {
        let rows = try await database.query("SELECT * FROM recommendation_decisions;")
        var result: [String: RecommendationDecision] = [:]
        for row in rows {
            guard let signature = row.string("signature"),
                  let decision = row.string("decision").flatMap(RecommendationDecision.init(rawValue:))
            else { continue }
            result[signature] = decision
        }
        return result
    }

    public func recordDecision(signature: String, decision: RecommendationDecision, at: Date) async throws {
        try await database.executeBatch([
            Statement(
                """
                INSERT INTO recommendation_decisions (signature, decision, decided_at) VALUES (?,?,?)
                ON CONFLICT(signature) DO UPDATE SET decision = excluded.decision, decided_at = excluded.decided_at;
                """,
                [.text(signature), .text(decision.rawValue), .date(at)]
            ),
        ])
    }

    static func upsert(_ template: RecurrenceTemplate) throws -> Statement {
        try upsertStatement(template)
    }

    /// `nil` (logged) when the stored rule cannot be decoded.
    static func map(_ row: Row) throws -> RecurrenceTemplate? {
        do {
            return try decode(row)
        } catch let error as DomainError {
            logger.error("Unreadable template: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}

extension TemplateStore: TableMapping {
    static let table = "recurrence_templates"
    static let columns = [
        "id", "title", "details", "category_id", "priority", "estimated_minutes", "rule",
        "scheduled_start_minutes", "is_active", "source", "last_generated_day", "created_at",
    ]
    /// `source` and `created_at` describe where the template came from and
    /// never change after creation.
    static let updatedColumns = columns.filter { !["id", "source", "created_at"].contains($0) }

    static func values(_ template: RecurrenceTemplate) throws -> [SQLValue] {
        [
            .text(template.id.rawValue),
            .text(template.title),
            .text(template.details),
            .text(template.categoryID?.rawValue),
            .int(template.priority.rawValue),
            .int(template.estimatedMinutes),
            .text(try JSONCoding.encode(template.rule)),
            .int(template.scheduledStartMinutes),
            .bool(template.isActive),
            .text(template.source.rawValue),
            .day(template.lastGeneratedDay),
            .date(template.createdAt),
        ]
    }

    static func decode(_ row: Row) throws -> RecurrenceTemplate {
        let id: TemplateID = try row.identifier("id", in: "template")
        guard let rule = JSONCoding.decode(RecurrenceRule.self, from: row.string("rule")) else {
            throw DomainError.persistence("template \(id.rawValue): recurrence rule cannot be decoded.")
        }
        return RecurrenceTemplate(
            id: id,
            title: try row.requireString("title", in: "template"),
            details: row.string("details") ?? "",
            categoryID: row.identifier("category_id"),
            priority: row.value("priority", default: .medium),
            estimatedMinutes: row.int("estimated_minutes"),
            rule: rule,
            scheduledStartMinutes: row.int("scheduled_start_minutes"),
            isActive: row.bool("is_active"),
            source: row.value("source", default: .manual),
            lastGeneratedDay: row.day("last_generated_day"),
            createdAt: row.date("created_at") ?? Date()
        )
    }
}

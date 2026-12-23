import Foundation
import Domain

extension DatabaseStack {
    /// Empties the database in one transaction: all of it goes, or none.
    public func erase(_ scope: EraseScope) async throws {
        // Children before parents, so no foreign key is left dangling.
        var tables = [
            "checklist_items", "habit_checks", "habits", "screen_captures", "attachments", "reminders", "daily_plan_items", "daily_plans", "notes", "task_events",
            "work_sessions", "tasks", "projects", "recurrence_templates", "recommendation_decisions",
            "calendar_events_seen", "calendars_known",
        ]
        if scope == .everything { tables += ["categories", "settings"] }
        var statements = tables.map { Statement("DELETE FROM \($0);", []) }
        if scope == .everything { statements += TaskCategory.defaults().map(CategoryStore.upsert) }
        try await database.executeBatch(statements)
    }
}

import Foundation
import Domain

// Checklists, habits, projects and screen captures: simple rows, all written
// through `ChangeSet`, so a store only has to read.

public struct ChecklistStore: ChecklistRepository {
    let database: SQLiteDatabase

    public func items(taskID: TaskID) async throws -> [ChecklistItem] {
        try await Self.fetch(database, "WHERE task_id = ? ORDER BY position, created_at, id", [.text(taskID.rawValue)])
    }
}

extension ChecklistStore: TableMapping {
    static let table = "checklist_items"
    static let columns = ["id", "task_id", "title", "position", "created_at", "done_at"]
    static let updatedColumns = ["title", "position", "done_at"]

    static func values(_ item: ChecklistItem) -> [SQLValue] {
        [
            .text(item.id.rawValue), .text(item.taskID.rawValue), .text(item.title), .int(item.position),
            .date(item.createdAt), .date(item.doneAt),
        ]
    }

    static func decode(_ row: Row) throws -> ChecklistItem {
        ChecklistItem(
            id: try row.identifier("id", in: "checklist item"), taskID: try row.identifier("task_id", in: "checklist item"),
            title: row.string("title") ?? "", position: row.int("position") ?? 0,
            createdAt: row.date("created_at") ?? Date(), doneAt: row.date("done_at")
        )
    }
}

public struct HabitStore: HabitRepository {
    let database: SQLiteDatabase

    public func habits() async throws -> [Habit] { try await Self.fetch(database, "ORDER BY position, start_day, id") }

    public func checks(since day: EpochDay?) async throws -> [HabitCheck] {
        try await HabitCheckTable.fetch(database, "WHERE day >= ? ORDER BY day, habit_id", [.int(day?.value ?? Int(Int32.min))])
    }
}

extension HabitStore: TableMapping {
    static let table = "habits"
    static let columns = ["id", "title", "symbol", "color_hex", "schedule", "position", "start_day", "archived_at"]
    static let updatedColumns = ["title", "symbol", "color_hex", "schedule", "position", "archived_at"]

    static func values(_ habit: Habit) throws -> [SQLValue] {
        [
            .text(habit.id.rawValue), .text(habit.title), .text(habit.symbolName), .text(habit.colorHex),
            .text(try JSONCoding.encode(habit.schedule)), .int(habit.position), .day(habit.startDay), .date(habit.archivedAt),
        ]
    }

    static func decode(_ row: Row) throws -> Habit {
        Habit(
            id: try row.identifier("id", in: "habit"), title: row.string("title") ?? "",
            symbolName: row.string("symbol") ?? "leaf", colorHex: row.string("color_hex") ?? "#30D158",
            schedule: JSONCoding.decode(Habit.Schedule.self, from: row.string("schedule")) ?? .days(Set(Weekday.allCases)),
            position: row.int("position") ?? 0, startDay: row.day("start_day") ?? EpochDay(0), archivedAt: row.date("archived_at")
        )
    }
}

enum HabitCheckTable: TableMapping {
    static let table = "habit_checks"
    static let columns = ["habit_id", "day"]
    static let conflictTarget = "habit_id, day"
    static let updatedColumns: [String] = []

    static func values(_ check: HabitCheck) -> [SQLValue] { [.text(check.habitID.rawValue), .day(check.day)] }

    static func decode(_ row: Row) throws -> HabitCheck {
        HabitCheck(habitID: try row.identifier("habit_id", in: "habit check"), day: row.day("day") ?? EpochDay(0))
    }
}

public struct ProjectStore: ProjectRepository {
    let database: SQLiteDatabase

    public func projects() async throws -> [Project] {
        try await Self.fetch(database, "ORDER BY archived_at IS NOT NULL, target_day IS NULL, target_day, created_at, id")
    }
}

extension ProjectStore: TableMapping {
    static let table = "projects"
    static let columns = ["id", "title", "details", "color_hex", "target_day", "created_at", "archived_at"]
    static let updatedColumns = ["title", "details", "color_hex", "target_day", "archived_at"]

    static func values(_ project: Project) -> [SQLValue] {
        [
            .text(project.id.rawValue), .text(project.title), .text(project.details), .text(project.colorHex),
            .day(project.targetDay), .date(project.createdAt), .date(project.archivedAt),
        ]
    }

    static func decode(_ row: Row) throws -> Project {
        Project(
            id: try row.identifier("id", in: "project"), title: row.string("title") ?? "", details: row.string("details") ?? "",
            colorHex: row.string("color_hex") ?? "#5E5CE6", targetDay: row.day("target_day"),
            createdAt: row.date("created_at") ?? Date(), archivedAt: row.date("archived_at")
        )
    }
}

public struct ScreenCaptureStore: ScreenCaptureRepository {
    let database: SQLiteDatabase

    public func captures(in range: ClosedRange<Int>) async throws -> [ScreenCapture] {
        try await Self.fetch(database, "WHERE day BETWEEN ? AND ? ORDER BY taken_at", [.int(range.lowerBound), .int(range.upperBound)])
    }

    public func captures(taskID: TaskID) async throws -> [ScreenCapture] {
        try await Self.fetch(database, "WHERE task_id = ? ORDER BY taken_at", [.text(taskID.rawValue)])
    }

    public func stored() async throws -> [ScreenCapture] {
        try await Self.fetch(database, "WHERE file_name IS NOT NULL ORDER BY taken_at")
    }
}

extension ScreenCaptureStore: TableMapping {
    static let table = "screen_captures"
    static let columns = ["id", "taken_at", "day", "task_id", "file_name", "byte_size", "is_unchanged", "deleted_at", "sent_at"]
    static let updatedColumns = ["file_name", "byte_size", "deleted_at", "sent_at"]

    static func values(_ capture: ScreenCapture) -> [SQLValue] {
        [
            .text(capture.id.rawValue), .date(capture.takenAt), .day(capture.day), .text(capture.taskID?.rawValue),
            .text(capture.fileName), .int(capture.byteSize), .bool(capture.isUnchanged), .date(capture.deletedAt), .date(capture.sentAt),
        ]
    }

    static func decode(_ row: Row) throws -> ScreenCapture {
        ScreenCapture(
            id: try row.identifier("id", in: "capture"), takenAt: row.date("taken_at") ?? Date(), day: row.day("day") ?? EpochDay(0),
            taskID: row.identifier("task_id"), fileName: row.string("file_name"), byteSize: row.int("byte_size") ?? 0,
            isUnchanged: row.bool("is_unchanged"), deletedAt: row.date("deleted_at"), sentAt: row.date("sent_at")
        )
    }
}

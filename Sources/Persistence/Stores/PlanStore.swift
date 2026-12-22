import Foundation
import Domain

public struct PlanStore: DailyPlanRepository {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func plan(day: EpochDay) async throws -> DailyPlan? {
        try await Self.fetchFirst(database, "WHERE day = ?", [.int(day.value)])
    }

    public func plans(in range: ClosedRange<Int>) async throws -> [DailyPlan] {
        try await Self.fetch(
            database,
            "WHERE day BETWEEN ? AND ? ORDER BY day",
            [.int(range.lowerBound), .int(range.upperBound)]
        )
    }

    public func save(_ plan: DailyPlan) async throws {
        try await database.executeBatch([Self.upsert(plan)])
    }

    static func upsert(_ plan: DailyPlan) -> Statement {
        Statement(upsertSQL, values(plan))
    }

    static func map(_ row: Row) -> DailyPlan { decode(row) }
}

extension PlanStore: TableMapping {
    static let table = "daily_plans"
    static let columns = ["day", "capacity_minutes", "confirmed_at", "reviewed_at", "summary", "blockers", "workday_start", "workday_end", "overtime_minutes"]
    static let conflictTarget = "day"
    static let updatedColumns = ["capacity_minutes", "confirmed_at", "reviewed_at", "summary", "blockers", "workday_start", "workday_end", "overtime_minutes"]

    static func values(_ plan: DailyPlan) -> [SQLValue] {
        [
            .int(plan.day.value),
            .int(plan.capacityMinutes),
            .date(plan.confirmedAt),
            .date(plan.reviewedAt),
            .text(plan.summary),
            .text(plan.blockers),
            .int(plan.workdayStartMinutes),
            .int(plan.workdayEndMinutes),
            .int(plan.overtimeMinutes),
        ]
    }

    static func decode(_ row: Row) -> DailyPlan {
        DailyPlan(
            day: row.day("day") ?? EpochDay(0),
            capacityMinutes: row.int("capacity_minutes") ?? 480,
            confirmedAt: row.date("confirmed_at"),
            reviewedAt: row.date("reviewed_at"),
            summary: row.string("summary") ?? "",
            blockers: row.string("blockers") ?? "",
            workdayStartMinutes: row.int("workday_start"),
            workdayEndMinutes: row.int("workday_end"),
            overtimeMinutes: row.int("overtime_minutes")
        )
    }
}

import Foundation

public struct DayStatistics: Hashable, Sendable, Identifiable {
    public var id: Int { day.value }
    public let day: EpochDay
    public let plannedCount: Int
    public let completedCount: Int
    public let openCount: Int
    public let overdueCount: Int
    public let cancelledCount: Int
    public let estimatedMinutes: Int
    public let actualMinutes: Int

    public var completionRate: Double {
        let denominator = plannedCount
        return denominator > 0 ? Double(completedCount) / Double(denominator) : 0
    }

    public var estimateAccuracy: Double? {
        guard estimatedMinutes > 0, actualMinutes > 0 else { return nil }
        return Double(actualMinutes) / Double(estimatedMinutes)
    }
}

public struct BreakdownSlice: Hashable, Sendable, Identifiable {
    public var id: String { label }
    public let label: String
    public let count: Int
    public let minutes: Int
    public let colorHex: String
}

public struct RangeStatistics: Hashable, Sendable {
    public let range: ClosedRange<Int>
    public let days: [DayStatistics]
    public let totalTasks: Int
    public let completedTasks: Int
    public let openTasks: Int
    public let overdueTasks: Int
    public let cancelledTasks: Int
    public let estimatedMinutes: Int
    public let actualMinutes: Int
    public let byCategory: [BreakdownSlice]
    public let byPriority: [BreakdownSlice]

    public var completionRate: Double {
        totalTasks > 0 ? Double(completedTasks) / Double(totalTasks) : 0
    }

    public var averageDailyCompleted: Double {
        days.isEmpty ? 0 : Double(completedTasks) / Double(days.count)
    }
}

/// Turns raw records into the numbers shown on the dashboard, the reports
/// screen and the Excel productivity sheet. One implementation, three consumers.
public struct ProductivityAnalyzer: Sendable {
    private let calendar: Calendar
    private let settings: AppSettings

    public init(calendar: Calendar, settings: AppSettings) {
        self.calendar = calendar
        self.settings = settings
    }

    /// Day a task belongs to for reporting: the day it was completed, else the
    /// day it was planned for, else the day it was created.
    public func reportingDay(for task: WorkTask) -> EpochDay {
        if let completedAt = task.completedAt { return calendar.epochDay(for: completedAt) }
        if let plannedDay = task.plannedDay { return plannedDay }
        return calendar.epochDay(for: task.createdAt)
    }

    public func statistics(
        range: ClosedRange<Int>,
        tasks: [WorkTask],
        sessions: [WorkSession],
        categories: [TaskCategory],
        now: Date
    ) -> RangeStatistics {
        let relevant = tasks.filter { range.contains(reportingDay(for: $0).value) }

        var actualByDay: [EpochDay: Int] = [:]
        for session in sessions {
            for (day, minutes) in session.minutesPerDay(now: now, calendar: calendar) where range.contains(day.value) {
                actualByDay[day, default: 0] += minutes
            }
        }

        let grouped = Dictionary(grouping: relevant, by: reportingDay)
        let days = range.map { value -> DayStatistics in
            let day = EpochDay(value)
            let dayTasks = grouped[day] ?? []
            return DayStatistics(
                day: day,
                plannedCount: dayTasks.count(where: { $0.status != .cancelled }),
                completedCount: dayTasks.count(where: { $0.status == .completed }),
                openCount: dayTasks.count(where: { $0.status.isOpen }),
                overdueCount: dayTasks.count(where: { $0.isOverdue(at: now, calendar: calendar) }),
                cancelledCount: dayTasks.count(where: { $0.status == .cancelled }),
                estimatedMinutes: dayTasks
                    .filter { $0.status != .cancelled }
                    .reduce(0) { $0 + $1.plannedMinutes(default: settings.defaultEstimateMinutes) },
                actualMinutes: actualByDay[day] ?? 0
            )
        }

        let minutesByTask = actualMinutesByTask(sessions: sessions, now: now)
        let categoriesByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })

        let byCategory = Dictionary(grouping: relevant) { task in
            task.displayCategoryName(in: categoriesByID)
        }
        .map { name, group in
            BreakdownSlice(
                label: name,
                count: group.count,
                minutes: group.reduce(0) { $0 + (minutesByTask[$1.id] ?? 0) },
                colorHex: categories.first(where: { $0.name == name })?.colorHex ?? "#8E8E93"
            )
        }
        .sorted { $0.count > $1.count }

        let byPriority = Priority.allCases.reversed().map { priority in
            let group = relevant.filter { $0.priority == priority }
            return BreakdownSlice(
                label: priority.title,
                count: group.count,
                minutes: group.reduce(0) { $0 + (minutesByTask[$1.id] ?? 0) },
                colorHex: Self.priorityColorHex(priority)
            )
        }
        .filter { $0.count > 0 }

        return RangeStatistics(
            range: range,
            days: days,
            totalTasks: relevant.count,
            completedTasks: relevant.count(where: { $0.status == .completed }),
            openTasks: relevant.count(where: { $0.status.isOpen }),
            overdueTasks: relevant.count(where: { $0.isOverdue(at: now, calendar: calendar) }),
            cancelledTasks: relevant.count(where: { $0.status == .cancelled }),
            estimatedMinutes: days.reduce(0) { $0 + $1.estimatedMinutes },
            actualMinutes: days.reduce(0) { $0 + $1.actualMinutes },
            byCategory: byCategory,
            byPriority: byPriority
        )
    }

    public func actualMinutesByTask(sessions: [WorkSession], now: Date) -> [TaskID: Int] {
        sessions.reduce(into: [TaskID: Int]()) { result, session in
            result[session.taskID, default: 0] += session.seconds(now: now) / 60
        }
    }

    public static func priorityColorHex(_ priority: Priority) -> String {
        switch priority {
        case .critical: "#FF453A"
        case .high: "#FF9F0A"
        case .medium: "#0A84FF"
        case .low: "#8E8E93"
        }
    }
}

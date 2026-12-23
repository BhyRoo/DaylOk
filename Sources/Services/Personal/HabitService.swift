import Foundation
import Domain

public struct HabitProgress: Identifiable, Hashable, Sendable {
    public var id: HabitID { habit.id }
    public var habit: Habit
    public var statistics: HabitStatistics
    public var checkedDays: Set<EpochDay>
}

/// Habits and their daily checks. Nothing here touches tasks, capacity or velocity.
public struct HabitService: Sendable {
    let habits: any HabitRepository
    let writer: any PersistenceWriting
    let timeSource: any TimeSource

    public func progress(includeArchived: Bool = false) async throws -> [HabitProgress] {
        let calculator = HabitCalculator(calendar: timeSource.calendar)
        let today = timeSource.today
        let checks = Dictionary(grouping: try await habits.checks(since: nil), by: \.habitID).mapValues { Set($0.map(\.day)) }
        return try await habits.habits()
            .filter { includeArchived || $0.archivedAt == nil }
            .map { habit in
                let days = checks[habit.id] ?? []
                return HabitProgress(
                    habit: habit, statistics: calculator.statistics(for: habit, checked: days, today: today), checkedDays: days
                )
            }
    }

    public func save(_ habit: Habit) async throws {
        var habit = habit
        habit.title = habit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !habit.title.isEmpty else { throw DomainError.invalidInput("A habit needs a name.") }
        if case let .days(days) = habit.schedule, days.isEmpty {
            throw DomainError.invalidInput("Choose at least one day for this habit.")
        }
        let existing = try await habits.habits()
        if !existing.contains(where: { $0.id == habit.id }) {
            habit.position = (existing.map(\.position).max() ?? -1) + 1
        }
        var changes = ChangeSet()
        changes.habits = [habit]
        try await writer.commit(changes)
    }

    /// Past days can be filled in; the future cannot.
    public func setChecked(_ isChecked: Bool, _ habitID: HabitID, on day: EpochDay) async throws {
        guard day <= timeSource.today else { throw DomainError.invalidInput("That day has not come yet.") }
        var changes = ChangeSet()
        let check = HabitCheck(habitID: habitID, day: day)
        if isChecked { changes.habitChecks = [check] } else { changes.removedHabitChecks = [check] }
        try await writer.commit(changes)
    }

    public func setArchived(_ isArchived: Bool, _ habit: Habit) async throws {
        var habit = habit
        habit.archivedAt = isArchived ? timeSource.now : nil
        try await save(habit)
    }

    /// Deletes the habit with every check.
    public func delete(_ id: HabitID) async throws {
        var changes = ChangeSet()
        changes.deletedHabitIDs = [id]
        try await writer.commit(changes)
    }
}

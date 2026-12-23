import Foundation

public typealias HabitID = Identifier<Habit>

/// Something to do regularly. Separate from tasks: a habit takes no capacity
/// and earns no points.
public struct Habit: Identifiable, Hashable, Codable, Sendable {
    public enum Schedule: Hashable, Codable, Sendable {
        /// On these weekdays.
        case days(Set<Weekday>)
        /// Any `times` days of each week.
        case weekly(times: Int)
    }

    public var id: HabitID
    public var title: String
    public var symbolName: String
    public var colorHex: String
    public var schedule: Schedule
    public var position: Int
    public var startDay: EpochDay
    public var archivedAt: Date?

    public init(
        id: HabitID = HabitID(), title: String, symbolName: String = "leaf", colorHex: String = "#30D158",
        schedule: Schedule = .days(Set(Weekday.allCases)), position: Int = 0, startDay: EpochDay, archivedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.colorHex = colorHex
        self.schedule = schedule
        self.position = position
        self.startDay = startDay
        self.archivedAt = archivedAt
    }
}

public struct HabitCheck: Hashable, Codable, Sendable {
    public var habitID: HabitID
    public var day: EpochDay

    public init(habitID: HabitID, day: EpochDay) {
        self.habitID = habitID
        self.day = day
    }
}

/// How a habit is going.
public struct HabitStatistics: Hashable, Sendable {
    /// Days in a row, or weeks in a row for a weekly habit.
    public var currentStreak: Int
    public var longestStreak: Int
    public var isDueToday: Bool
    public var isDoneToday: Bool
    public var doneThisWeek: Int
    public var doneThisMonth: Int
    /// How often it was due this month so far.
    public var expectedThisMonth: Int

    public var monthRate: Double {
        expectedThisMonth > 0 ? min(1, Double(doneThisMonth) / Double(expectedThisMonth)) : 0
    }
}

public struct HabitCalculator: Sendable {
    private let calendar: Calendar

    public init(calendar: Calendar) { self.calendar = calendar }

    /// Today (or this week) never breaks a streak: there is still time.
    public func statistics(for habit: Habit, checked: Set<EpochDay>, today: EpochDay) -> HabitStatistics {
        let week = weekStart(of: today)
        let doneThisWeek = checked.count { $0 >= week && $0 <= today }
        let month = calendar.epochDay(for: calendar.dateInterval(of: .month, for: calendar.date(from: today))?.start ?? calendar.date(from: today))
        let doneThisMonth = checked.count { $0 >= month && $0 <= today }
        let from = max(month, habit.startDay)
        let elapsed = max(0, today.value - from.value + 1)

        let isDueToday: Bool, expected: Int, streaks: (current: Int, longest: Int)
        switch habit.schedule {
        case let .days(weekdays):
            func isDue(_ day: EpochDay) -> Bool { weekdays.contains(weekday(of: day)) }
            isDueToday = isDue(today)
            expected = (0..<elapsed).count { isDue(from.adding(days: $0)) }
            let first = min(checked.min() ?? habit.startDay, habit.startDay)
            let days = first <= today ? (first.value...today.value).map { EpochDay($0) } : []
            // A check on a day off counts, but a day off without one is no gap.
            streaks = Self.streaks(days.compactMap { day in
                checked.contains(day) ? true : (isDue(day) && day != today ? false : nil)
            })
        case let .weekly(times):
            let goal = max(1, times)
            isDueToday = doneThisWeek < goal || checked.contains(today)
            expected = Int((Double(elapsed) / 7 * Double(goal)).rounded(.up))
            let first = weekStart(of: min(checked.min() ?? habit.startDay, habit.startDay))
            let weeks = first <= week ? stride(from: first.value, through: week.value, by: 7).map { EpochDay($0) } : []
            streaks = Self.streaks(weeks.compactMap { start in
                let done = checked.count { $0 >= start && $0 < start.adding(days: 7) } >= goal
                return done ? true : (start == week ? nil : false)
            })
        }
        return HabitStatistics(
            currentStreak: streaks.current, longestStreak: streaks.longest,
            isDueToday: isDueToday, isDoneToday: checked.contains(today),
            doneThisWeek: doneThisWeek, doneThisMonth: doneThisMonth, expectedThisMonth: expected
        )
    }

    public func weekStart(of day: EpochDay) -> EpochDay {
        let number = calendar.component(.weekday, from: calendar.date(from: day))
        return day.adding(days: -((number - calendar.firstWeekday + 7) % 7))
    }

    private func weekday(of day: EpochDay) -> Weekday {
        Weekday(rawValue: calendar.component(.weekday, from: calendar.date(from: day))) ?? .monday
    }

    private static func streaks(_ results: [Bool]) -> (current: Int, longest: Int) {
        var run = 0, longest = 0
        for done in results {
            run = done ? run + 1 : 0
            longest = max(longest, run)
        }
        return (run, longest)
    }
}

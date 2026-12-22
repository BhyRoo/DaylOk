import Foundation
@testable import Domain

enum Fixture {
    /// A calendar pinned to a zone with daylight saving, so DST edge cases are
    /// exercised rather than accidentally avoided.
    static func calendar(timeZone identifier: String = "Europe/Berlin") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? .gmt
        calendar.firstWeekday = 2
        return calendar
    }

    static func date(_ string: String, calendar: Calendar) -> Date {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = string.count > 10 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        guard let date = formatter.date(from: string) else {
            fatalError("Fixture date \(string) is not parseable — fix the test, not the parser.")
        }
        return date
    }

    static func day(_ string: String, calendar: Calendar) -> EpochDay {
        calendar.epochDay(for: date(string, calendar: calendar))
    }

    static func task(
        _ title: String,
        priority: Priority = .medium,
        status: TaskStatus = .planned,
        day: EpochDay? = nil,
        start: Int? = nil,
        due: Date? = nil,
        estimate: Int? = nil,
        completedAt: Date? = nil,
        createdAt: Date = Date(timeIntervalSince1970: 1_000_000)
    ) -> WorkTask {
        WorkTask(
            title: title,
            priority: priority,
            status: status,
            plannedDay: day,
            scheduledStartMinutes: start,
            dueAt: due,
            estimatedMinutes: estimate,
            createdAt: createdAt,
            updatedAt: createdAt,
            completedAt: completedAt
        )
    }
}

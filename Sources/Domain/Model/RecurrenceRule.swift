import Foundation

public enum Weekday: Int, Codable, CaseIterable, Sendable, Comparable {
    case sunday = 1, monday, tuesday, wednesday, thursday, friday, saturday

    public static func < (lhs: Weekday, rhs: Weekday) -> Bool { lhs.rawValue < rhs.rawValue }

    public static let workdays: Set<Weekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]

    public var shortName: String {
        switch self {
        case .sunday: "Sun"
        case .monday: "Mon"
        case .tuesday: "Tue"
        case .wednesday: "Wed"
        case .thursday: "Thu"
        case .friday: "Fri"
        case .saturday: "Sat"
        }
    }
}

/// Recurrence is expressed in calendar days, never in seconds, so a rule
/// survives daylight-saving transitions and time-zone moves unchanged.
public enum RecurrenceRule: Hashable, Codable, Sendable {
    case daily(interval: Int)
    case weekdays
    case weekly(interval: Int, days: Set<Weekday>)
    case monthly(interval: Int, dayOfMonth: Int)
    case everyNDays(Int)

    public var title: String {
        switch self {
        case let .daily(interval):
            interval == 1 ? "Every day" : "Every \(interval) days"
        case .weekdays:
            "Every weekday"
        case let .weekly(interval, days):
            weeklyTitle(interval: interval, days: days)
        case let .monthly(interval, dayOfMonth):
            interval == 1 ? "Monthly on day \(dayOfMonth)" : "Every \(interval) months on day \(dayOfMonth)"
        case let .everyNDays(days):
            "Every \(days) days"
        }
    }

    private func weeklyTitle(interval: Int, days: Set<Weekday>) -> String {
        let names = days.sorted().map(\.shortName).joined(separator: ", ")
        let prefix = interval == 1 ? "Weekly" : "Every \(interval) weeks"
        return names.isEmpty ? prefix : "\(prefix) on \(names)"
    }

    /// Guards against rules that would never fire or would fire every instant.
    public func validated() throws -> RecurrenceRule {
        switch self {
        case let .daily(interval) where interval < 1,
             let .everyNDays(interval) where interval < 1:
            throw DomainError.invalidInput("Recurrence interval must be at least 1 day.")
        case let .weekly(interval, days):
            guard interval >= 1 else { throw DomainError.invalidInput("Weekly interval must be at least 1.") }
            guard !days.isEmpty else { throw DomainError.invalidInput("Pick at least one weekday.") }
        case let .monthly(interval, dayOfMonth):
            guard interval >= 1 else { throw DomainError.invalidInput("Monthly interval must be at least 1.") }
            guard (1...31).contains(dayOfMonth) else { throw DomainError.invalidInput("Day of month must be 1–31.") }
        default:
            break
        }
        return self
    }
}

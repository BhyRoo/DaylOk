import Foundation

/// Injected source of "now" plus the calendar used for every date computation.
///
/// Every engine takes a `TimeSource` instead of calling `Date()` so that
/// recurrence, workload and overdue logic are deterministic under test and
/// correct across time-zone and daylight-saving changes.
public protocol TimeSource: Sendable {
    var now: Date { get }
    var calendar: Calendar { get }
}

public struct SystemTimeSource: TimeSource {
    private let timeZone: TimeZone?

    public init(timeZone: TimeZone? = nil) {
        self.timeZone = timeZone
    }

    public var now: Date { Date() }

    public var calendar: Calendar {
        var calendar = Calendar.current
        if let timeZone { calendar.timeZone = timeZone }
        calendar.firstWeekday = 2 // Monday: work weeks start on Monday.
        return calendar
    }
}

/// Deterministic time source for tests and previews.
public struct FixedTimeSource: TimeSource {
    public var now: Date
    public var calendar: Calendar

    public init(now: Date, calendar: Calendar = .gregorianMonday) {
        self.now = now
        self.calendar = calendar
    }
}

extension Calendar {
    public static let gregorianMonday: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }()
}

// MARK: - Day arithmetic

/// A calendar day identified by the number of days since the Gregorian date
/// 1970-01-01. The number names a *date on the wall calendar*, not an instant:
/// "21 December 2026" is the same `EpochDay` in Jakarta, Berlin and Los Angeles
/// and under any calendar system, so stored days never move when the user
/// changes time zone or calendar. Storing days as integers also keeps day
/// bucketing stable across DST and makes range queries index-friendly.
public struct EpochDay: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public var value: Int

    public init(_ value: Int) { self.value = value }

    public static func < (lhs: EpochDay, rhs: EpochDay) -> Bool { lhs.value < rhs.value }

    public func adding(days: Int) -> EpochDay { EpochDay(value + days) }

    public var description: String { "EpochDay(\(value))" }
}

extension Calendar {
    /// Start of the day containing `date`, in this calendar's time zone.
    public func dayStart(_ date: Date) -> Date { startOfDay(for: date) }

    /// The wall-calendar date that contains `date` in this calendar's time zone.
    public func epochDay(for date: Date) -> EpochDay {
        // Read the Gregorian year/month/day as seen in this time zone, then
        // count days to that date in UTC, where every day is exactly 86 400 s.
        let ymd = gregorianInSameZone.dateComponents([.year, .month, .day], from: date)
        guard let utcMidnight = Calendar.utcGregorian.date(from: ymd) else { return EpochDay(0) }
        let days = (utcMidnight.timeIntervalSince1970 / Self.secondsPerDay).rounded(.down)
        return EpochDay(Int(days))
    }

    /// Start of `day` in this calendar's time zone (the first valid instant,
    /// if midnight itself is skipped by a DST change).
    public func date(from day: EpochDay) -> Date {
        let utcMidnight = Date(timeIntervalSince1970: TimeInterval(day.value) * Self.secondsPerDay)
        let ymd = Calendar.utcGregorian.dateComponents([.year, .month, .day], from: utcMidnight)
        let calendar = gregorianInSameZone
        guard let local = calendar.date(from: ymd) else { return utcMidnight }
        return calendar.startOfDay(for: local)
    }

    private static let secondsPerDay: TimeInterval = 86_400

    private static let utcGregorian: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    /// This calendar if it is already Gregorian, otherwise a Gregorian calendar
    /// in the same time zone, so non-Gregorian user calendars (Buddhist,
    /// Japanese, …) still map to the same day numbers.
    private var gregorianInSameZone: Calendar {
        if identifier == .gregorian { return self }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// Number of whole calendar days between two instants (DST-safe).
    public func dayDistance(from: Date, to: Date) -> Int {
        epochDay(for: to).value - epochDay(for: from).value
    }

    public func isWeekend(day: EpochDay) -> Bool {
        isDateInWeekend(date(from: day))
    }

    /// Applies a wall-clock time (minutes from midnight) to a day. The time is
    /// set as hour and minute on the wall clock — not added as elapsed minutes
    /// — so 09:00 stays 09:00 on DST-change days. If the wall-clock time does
    /// not exist on that day the calendar moves it forward to the next valid
    /// instant; a repeated time resolves to its first occurrence. Minutes past
    /// 24:00 roll over into the following days.
    public func date(day: EpochDay, minutesFromMidnight minutes: Int) -> Date {
        let minutesPerDay = 24 * 60
        let extraDays = minutes >= 0 ? minutes / minutesPerDay : (minutes + 1) / minutesPerDay - 1
        let wallClock = minutes - extraDays * minutesPerDay
        let start = date(from: day.adding(days: extraDays))
        return self.date(
            bySettingHour: wallClock / 60,
            minute: wallClock % 60,
            second: 0,
            of: start,
            matchingPolicy: .nextTime
        ) ?? start
    }

    public func minutesFromMidnight(_ date: Date) -> Int {
        let components = dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }
}

extension TimeSource {
    public var today: EpochDay { calendar.epochDay(for: now) }
    public func epochDay(_ date: Date) -> EpochDay { calendar.epochDay(for: date) }
    public func date(_ day: EpochDay) -> Date { calendar.date(from: day) }
}

import Foundation

/// Calculates when a recurrence rule fires.
///
/// All arithmetic is done in calendar days against an anchor day, which keeps
/// results stable across daylight-saving transitions and time-zone changes —
/// adding "one day" is never "adding 86 400 seconds" here.
public struct RecurrenceEngine: Sendable {
    private let calendar: Calendar

    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    public init(timeSource: some TimeSource) {
        self.calendar = timeSource.calendar
    }

    /// True when `rule`, anchored at `anchor`, fires on `day`.
    public func matches(rule: RecurrenceRule, anchor: EpochDay, day: EpochDay) -> Bool {
        guard day >= anchor else { return false }
        switch rule {
        case let .daily(interval), let .everyNDays(interval):
            guard interval >= 1 else { return false }
            return (day.value - anchor.value) % interval == 0

        case .weekdays:
            return Weekday.workdays.contains(weekday(of: day))

        case let .weekly(interval, days):
            guard interval >= 1, days.contains(weekday(of: day)) else { return false }
            return weekIndex(day) % interval == weekIndex(anchor) % interval

        case let .monthly(interval, dayOfMonth):
            guard interval >= 1 else { return false }
            let date = calendar.date(from: day)
            let components = calendar.dateComponents([.year, .month, .day], from: date)
            guard let month = components.month, let year = components.year,
                  let currentDay = components.day else { return false }
            let anchorComponents = calendar.dateComponents([.year, .month], from: calendar.date(from: anchor))
            guard let anchorMonth = anchorComponents.month, let anchorYear = anchorComponents.year else { return false }
            let monthDistance = (year - anchorYear) * 12 + (month - anchorMonth)
            guard monthDistance >= 0, monthDistance % interval == 0 else { return false }
            return currentDay == effectiveDayOfMonth(dayOfMonth, in: date)
        }
    }

    /// Every day in `range` on which the rule fires.
    public func occurrences(
        rule: RecurrenceRule,
        anchor: EpochDay,
        in range: ClosedRange<Int>
    ) -> [EpochDay] {
        guard range.lowerBound <= range.upperBound else { return [] }
        return range
            .map(EpochDay.init)
            .filter { matches(rule: rule, anchor: anchor, day: $0) }
    }

    /// First firing strictly after `day`, searched over a bounded horizon so a
    /// malformed rule can never spin forever.
    public func nextOccurrence(
        rule: RecurrenceRule,
        anchor: EpochDay,
        after day: EpochDay,
        horizonDays: Int = 400
    ) -> EpochDay? {
        var candidate = max(day.value + 1, anchor.value)
        let limit = day.value + horizonDays
        while candidate <= limit {
            let probe = EpochDay(candidate)
            if matches(rule: rule, anchor: anchor, day: probe) { return probe }
            candidate += 1
        }
        return nil
    }

    // MARK: - Helpers

    private func weekday(of day: EpochDay) -> Weekday {
        let number = calendar.component(.weekday, from: calendar.date(from: day))
        return Weekday(rawValue: number) ?? .monday
    }

    /// Index of the week containing `day`, counted from the Unix epoch week.
    /// Uses the calendar's `firstWeekday`, so "every 2 weeks" lines up with the
    /// user's week boundaries rather than with an arbitrary date.
    private func weekIndex(_ day: EpochDay) -> Int {
        let date = calendar.date(from: day)
        guard let weekStart = calendar.dateInterval(of: .weekOfYear, for: date)?.start else {
            return day.value / 7
        }
        return calendar.epochDay(for: weekStart).value / 7
    }

    /// Clamps a day-of-month to the length of the month, so "monthly on the
    /// 31st" fires on 28/29/30 February rather than being skipped.
    private func effectiveDayOfMonth(_ requested: Int, in date: Date) -> Int {
        let lengthOfMonth = calendar.range(of: .day, in: .month, for: date)?.count ?? 31
        return min(requested, lengthOfMonth)
    }
}

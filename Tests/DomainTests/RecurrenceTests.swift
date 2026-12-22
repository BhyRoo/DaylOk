import Foundation
import Testing
@testable import Domain

@Suite("Recurrence")
struct RecurrenceTests {
    private let calendar = Fixture.calendar()

    @Test("Daily rules fire on every day from the anchor")
    func daily() {
        let engine = RecurrenceEngine(calendar: calendar)
        let anchor = Fixture.day("2026-03-02", calendar: calendar)
        let days = engine.occurrences(
            rule: .daily(interval: 1),
            anchor: anchor,
            in: anchor.value...(anchor.value + 6)
        )
        #expect(days.count == 7)
        #expect(days.first == anchor)
    }

    @Test("Weekday rules skip Saturday and Sunday")
    func weekdays() {
        let engine = RecurrenceEngine(calendar: calendar)
        let monday = Fixture.day("2026-03-02", calendar: calendar)
        let days = engine.occurrences(rule: .weekdays, anchor: monday, in: monday.value...(monday.value + 13))
        #expect(days.count == 10)
        let weekendHits = days.filter { calendar.isWeekend(day: $0) }
        #expect(weekendHits.isEmpty)
    }

    @Test("Weekly rules honour the chosen weekdays and interval")
    func weekly() {
        let engine = RecurrenceEngine(calendar: calendar)
        let monday = Fixture.day("2026-03-02", calendar: calendar)
        let weekly = engine.occurrences(
            rule: .weekly(interval: 1, days: [.monday, .thursday]),
            anchor: monday,
            in: monday.value...(monday.value + 13)
        )
        #expect(weekly.count == 4)

        let fortnightly = engine.occurrences(
            rule: .weekly(interval: 2, days: [.monday]),
            anchor: monday,
            in: monday.value...(monday.value + 27)
        )
        #expect(fortnightly.count == 2)
        #expect(fortnightly[1].value - fortnightly[0].value == 14)
    }

    @Test("Monthly on the 31st falls back to the last day of shorter months")
    func monthlyClamping() {
        let engine = RecurrenceEngine(calendar: calendar)
        let anchor = Fixture.day("2026-01-31", calendar: calendar)
        let days = engine.occurrences(
            rule: .monthly(interval: 1, dayOfMonth: 31),
            anchor: anchor,
            in: anchor.value...(anchor.value + 90)
        )
        let formatted = days.map { date -> String in
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.string(from: calendar.date(from: date))
        }
        #expect(formatted.contains("2026-01-31"))
        #expect(formatted.contains("2026-02-28"))
        #expect(formatted.contains("2026-03-31"))
    }

    @Test("Custom intervals keep their spacing across a DST transition")
    func dstSafeIntervals() {
        let engine = RecurrenceEngine(calendar: calendar)
        // Europe/Berlin moves to summer time on 2026-03-29.
        let anchor = Fixture.day("2026-03-25", calendar: calendar)
        let days = engine.occurrences(rule: .everyNDays(2), anchor: anchor, in: anchor.value...(anchor.value + 10))
        #expect(days.map(\.value) == stride(from: anchor.value, through: anchor.value + 10, by: 2).map { $0 })

        // And a daily rule still produces exactly one occurrence per calendar day.
        let daily = engine.occurrences(rule: .daily(interval: 1), anchor: anchor, in: anchor.value...(anchor.value + 10))
        #expect(daily.count == 11)
    }

    @Test("nextOccurrence never returns the current day and is bounded")
    func nextOccurrence() {
        let engine = RecurrenceEngine(calendar: calendar)
        let friday = Fixture.day("2026-03-06", calendar: calendar)
        let next = engine.nextOccurrence(rule: .weekdays, anchor: friday, after: friday)
        #expect(next == friday.adding(days: 3)) // Monday

        let impossible = engine.nextOccurrence(
            rule: .weekly(interval: 1, days: []),
            anchor: friday,
            after: friday,
            horizonDays: 30
        )
        #expect(impossible == nil)
    }

    @Test("Invalid rules are rejected rather than silently ignored")
    func validation() throws {
        #expect(throws: DomainError.self) { try RecurrenceRule.daily(interval: 0).validated() }
        #expect(throws: DomainError.self) { try RecurrenceRule.weekly(interval: 1, days: []).validated() }
        #expect(throws: DomainError.self) { try RecurrenceRule.monthly(interval: 1, dayOfMonth: 0).validated() }
        #expect(try RecurrenceRule.weekdays.validated() == .weekdays)
    }
}

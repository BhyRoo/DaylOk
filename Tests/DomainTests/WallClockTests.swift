import Foundation
import Testing
@testable import Domain

@Suite("Wall-clock times across DST")
struct WallClockTests {
    private let calendar = Fixture.calendar() // Europe/Berlin

    private func wallClock(_ date: Date) -> (day: EpochDay, hour: Int, minute: Int) {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return (calendar.epochDay(for: date), components.hour ?? -1, components.minute ?? -1)
    }

    @Test("09:00 stays 09:00 on the spring-forward day (Berlin 2026-03-29)")
    func springForward() {
        let day = Fixture.day("2026-03-29", calendar: calendar)
        let nine = calendar.date(day: day, minutesFromMidnight: 9 * 60)
        #expect(wallClock(nine) == (day, 9, 0))
        #expect(calendar.minutesFromMidnight(nine) == 9 * 60)
        #expect(nine == Fixture.date("2026-03-29 09:00", calendar: calendar))
        // 01:30 is before the change and is unaffected.
        #expect(wallClock(calendar.date(day: day, minutesFromMidnight: 90)) == (day, 1, 30))
    }

    @Test("A skipped wall-clock time moves forward to the next valid instant")
    func skippedTime() {
        let day = Fixture.day("2026-03-29", calendar: calendar)
        // 02:30 does not exist in Berlin that night; clocks jump 02:00 → 03:00.
        let skipped = calendar.date(day: day, minutesFromMidnight: 2 * 60 + 30)
        let (resolvedDay, hour, _) = wallClock(skipped)
        #expect(resolvedDay == day)
        #expect(hour == 3)
        #expect(skipped > calendar.date(day: day, minutesFromMidnight: 90))
    }

    @Test("09:00 stays 09:00 on the fall-back day (Berlin 2026-10-25)")
    func fallBack() {
        let day = Fixture.day("2026-10-25", calendar: calendar)
        let nine = calendar.date(day: day, minutesFromMidnight: 9 * 60)
        #expect(wallClock(nine) == (day, 9, 0))
        #expect(nine == Fixture.date("2026-10-25 09:00", calendar: calendar))
        let evening = calendar.date(day: day, minutesFromMidnight: 17 * 60 + 30)
        #expect(wallClock(evening) == (day, 17, 30))
        // The repeated 02:30 resolves to its first (summer-time) occurrence.
        let repeated = calendar.date(day: day, minutesFromMidnight: 2 * 60 + 30)
        #expect(wallClock(repeated) == (day, 2, 30))
        #expect(calendar.timeZone.isDaylightSavingTime(for: repeated))
    }

    @Test("Minutes past midnight roll over into the next day")
    func rollover() {
        let day = Fixture.day("2026-03-28", calendar: calendar)
        let late = calendar.date(day: day, minutesFromMidnight: 24 * 60 + 9 * 60)
        #expect(wallClock(late) == (day.adding(days: 1), 9, 0))
        let early = calendar.date(day: day, minutesFromMidnight: -60)
        #expect(wallClock(early) == (day.adding(days: -1), 23, 0))
    }
}

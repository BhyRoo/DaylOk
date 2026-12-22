import Foundation
import Testing
@testable import Domain

@Suite("Epoch days")
struct EpochDayTests {
    private static let zones = [
        "Asia/Jakarta", "America/Los_Angeles", "UTC", "Europe/Berlin",
        "Pacific/Kiritimati", "Pacific/Pago_Pago", "America/Sao_Paulo",
    ]

    private func calendar(_ zone: String, _ identifier: Calendar.Identifier = .gregorian) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    @Test("The same wall-calendar date has the same number in every time zone", arguments: zones)
    func sameDateSameNumber(zone: String) {
        let calendar = calendar(zone)
        #expect(Fixture.day("1970-01-01", calendar: calendar) == EpochDay(0))
        #expect(Fixture.day("2026-12-21", calendar: calendar) == EpochDay(20808))
        // Late in the evening is still the same day.
        #expect(Fixture.day("2026-12-21 23:59", calendar: calendar) == EpochDay(20808))
    }

    @Test("Non-Gregorian user calendars map to the same day numbers")
    func nonGregorianCalendars() {
        let gregorian = calendar("Asia/Jakarta")
        let instant = Fixture.date("2026-12-21 10:00", calendar: gregorian)
        for identifier in [Calendar.Identifier.buddhist, .japanese, .islamicUmmAlQura] {
            let other = calendar("Asia/Jakarta", identifier)
            #expect(other.epochDay(for: instant) == EpochDay(20808))
            #expect(other.date(from: EpochDay(20808)) == gregorian.date(from: EpochDay(20808)))
        }
    }

    @Test("date(from:) is the start of that day and inverts epochDay(for:)", arguments: zones)
    func roundTrip(zone: String) {
        let calendar = calendar(zone)
        // Covers 1970 plus several years of DST transitions, including
        // São Paulo 2018-11-04 where midnight itself did not exist.
        for value in Array(-3...3) + Array(stride(from: 17_800, through: 20_900, by: 1)) {
            let day = EpochDay(value)
            let start = calendar.date(from: day)
            #expect(calendar.epochDay(for: start) == day)
            #expect(calendar.startOfDay(for: start) == start)
            #expect(calendar.epochDay(for: start.addingTimeInterval(-1)) == day.adding(days: -1))
        }
    }
}

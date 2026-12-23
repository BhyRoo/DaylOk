import Foundation
import Testing
@testable import Domain

@Suite("Calendar changes")
struct CalendarDifferTests {
    private let calendar = Fixture.calendar()
    private let work = CalendarInfo(id: "work", title: "Work", colorHex: "#000000", sourceTitle: "")
    private func date(_ text: String) -> Date { Fixture.date(text, calendar: calendar) }

    private func event(_ id: String, _ start: String, series: String? = nil, calendar: String = "work") -> CalendarEvent {
        CalendarEvent(id: id, seriesID: series, calendarID: calendar, calendarTitle: calendar, title: id,
                      start: date(start), end: date(start).addingTimeInterval(1800))
    }

    private func diff(
        _ previous: CalendarDiffer.Result?, _ events: [CalendarEvent], at now: String,
        calendars: [CalendarInfo]? = nil, hidden: Set<String> = []
    ) -> CalendarDiffer.Result {
        CalendarDiffer(calendar: calendar).diff(
            seen: previous?.events ?? [], known: previous?.calendars ?? [], current: events,
            calendars: calendars ?? [work], hidden: hidden, now: date(now)
        )
    }

    private func changes(_ result: CalendarDiffer.Result) -> [String: SeenEvent.Change] {
        Dictionary(uniqueKeysWithValues: result.events.compactMap { row in row.change.map { (row.id, $0) } })
    }

    @Test("The first look reports nothing; later only new events within 14 days")
    func firstLookAndNew() {
        let first = diff(nil, [event("old", "2026-03-04 10:00")], at: "2026-03-02 08:00")
        #expect(changes(first).isEmpty)
        let second = diff(first, [
            event("old", "2026-03-04 10:00"), event("near", "2026-03-16 10:00"), event("far", "2026-03-17 10:00"),
        ], at: "2026-03-02 09:00")
        #expect(changes(second) == ["near": .added])
        // The far one was remembered, so it is not new once it comes near.
        let third = diff(second, [event("near", "2026-03-16 10:00"), event("far", "2026-03-17 10:00")], at: "2026-03-10 09:00")
        #expect(changes(third) == ["near": .added])
    }

    @Test("A series is one line, and later occurrences are not news")
    func series() {
        let first = diff(nil, [], at: "2026-03-02 08:00")
        let days = (3...12).map { event("s@\($0)", String(format: "2026-03-%02d 09:00", $0), series: "s") }
        let second = diff(first, days, at: "2026-03-02 09:00")
        #expect(changes(second) == ["s@3": .added])
        let third = diff(second, days + [event("s@13", "2026-03-13 09:00", series: "s")], at: "2026-03-02 10:00")
        #expect(changes(third) == ["s@3": .added])
    }

    @Test("Moving keeps the original time; moving back clears it")
    func moved() {
        let first = diff(nil, [event("m", "2026-03-04 10:00")], at: "2026-03-02 08:00")
        let second = diff(first, [event("m", "2026-03-04 11:00")], at: "2026-03-02 09:00")
        let third = diff(second, [event("m", "2026-03-05 12:00")], at: "2026-03-02 10:00")
        #expect(third.events.first?.change == .moved)
        #expect(third.events.first?.previousStart == date("2026-03-04 10:00"))
        #expect(changes(diff(third, [event("m", "2026-03-04 10:00")], at: "2026-03-02 11:00")).isEmpty)
    }

    @Test("A rescheduled series is one move, not many new and cancelled events")
    func seriesMoved() {
        let before = (3...6).map { event("s@a\($0)", "2026-03-0\($0) 09:00", series: "s") }
        let after = (3...6).map { event("s@b\($0)", "2026-03-0\($0) 10:00", series: "s") }
        let result = diff(diff(nil, before, at: "2026-03-02 08:00"), after, at: "2026-03-02 09:00")
        #expect(changes(result) == ["s@b3": .moved])
        #expect(result.events.first { $0.change == .moved }?.previousStart == date("2026-03-03 09:00"))
    }

    @Test("Cancelled stays until its time passes; a removed calendar is silent")
    func cancelled() {
        let first = diff(nil, [event("m", "2026-03-04 10:00")], at: "2026-03-02 08:00")
        let second = diff(first, [], at: "2026-03-02 09:00")
        #expect(changes(second) == ["m": .cancelled])
        #expect(changes(diff(second, [], at: "2026-03-03 09:00")) == ["m": .cancelled])
        #expect(diff(second, [], at: "2026-03-04 12:00").events.isEmpty)
        #expect(diff(first, [], at: "2026-03-02 09:00", calendars: [CalendarInfo(id: "x", title: "", colorHex: "", sourceTitle: "")]).events.isEmpty)
        // Added and removed before the user looked: nothing to tell.
        let added = diff(first, [event("m", "2026-03-04 10:00"), event("n", "2026-03-05 10:00")], at: "2026-03-02 09:00")
        #expect(changes(diff(added, [event("m", "2026-03-04 10:00")], at: "2026-03-02 10:00")).isEmpty)
    }

    @Test("A new calendar is one entry; hidden calendars are never reported")
    func newCalendar() {
        let ops = CalendarInfo(id: "ops", title: "Ops", colorHex: "#000000", sourceTitle: "")
        let first = diff(nil, [], at: "2026-03-02 08:00")
        let events = (3...9).map { event("o\($0)", "2026-03-0\($0) 09:00", calendar: "ops") }
        let shown = diff(first, events, at: "2026-03-02 09:00", calendars: [work, ops])
        #expect(changes(shown).isEmpty)
        #expect(shown.calendars.first { $0.id == "ops" }?.addedAt == date("2026-03-02 09:00"))
        let hidden = diff(first, events, at: "2026-03-02 09:00", calendars: [work, ops], hidden: ["ops"])
        #expect(hidden.calendars.allSatisfy { $0.addedAt == nil })
    }

    @Test("Only links to meeting services are offered")
    func links() {
        var meeting = event("m", "2026-03-04 10:00")
        meeting.notes = "Agenda: https://example.com/a\nJoin https://us02web.zoom.us/j/123?pwd=x"
        #expect(MeetingLink.find(in: meeting)?.host() == "us02web.zoom.us")
        meeting.notes = "https://zoom.us.evil.example/j/1 http://zoom.us/j/1"
        #expect(MeetingLink.find(in: meeting) == nil)
    }
}

import Foundation
import Testing
@testable import Domain

@Suite("Day agenda: tasks and calendar events")
struct DayAgendaTests {
    private let calendar = Fixture.calendar()
    private var day: EpochDay { Fixture.day("2026-03-03", calendar: calendar) }

    private func builder() -> DayAgendaBuilder {
        DayAgendaBuilder(calendar: calendar, defaultEstimateMinutes: 30)
    }

    private func event(
        _ id: String, _ start: String, _ end: String,
        participation: CalendarEvent.Participation = .accepted, allDay: Bool = false
    ) -> CalendarEvent {
        CalendarEvent(
            id: id, calendarID: "work", calendarTitle: "Work", title: id,
            start: Fixture.date(start, calendar: calendar), end: Fixture.date(end, calendar: calendar),
            isAllDay: allDay, participation: participation
        )
    }

    @Test("A meeting on top of planned work is a conflict")
    func taskEventConflict() {
        let task = Fixture.task("Deploy", day: day, start: 10 * 60, estimate: 60)
        let agenda = builder().agenda(for: day, tasks: [task], events: [event("Review", "2026-03-03 10:30", "2026-03-03 11:30")])

        #expect(agenda.conflicts.count == 1)
        #expect(agenda.conflicts[0].overlapMinutes == 30)
        #expect(agenda.entries.filter(\.hasConflict).count == 2)
        #expect(agenda.entries.map(\.startMinutes) == [600, 630])
    }

    @Test("Two meetings at once are a conflict too; back-to-back is not")
    func eventEventConflict() {
        let agenda = builder().agenda(for: day, tasks: [], events: [
            event("A", "2026-03-03 09:00", "2026-03-03 10:00"),
            event("B", "2026-03-03 09:30", "2026-03-03 10:30"),
            event("C", "2026-03-03 10:30", "2026-03-03 11:00"),
        ])
        #expect(agenda.conflicts.map(\.id) == ["event:A|event:B"])
    }

    @Test("Declined, all-day and finished items never conflict")
    func nonBlockingItems() {
        var done = Fixture.task("Done already", day: day, start: 9 * 60, estimate: 60)
        done.status = .completed
        let agenda = builder().agenda(for: day, tasks: [done], events: [
            event("Declined", "2026-03-03 09:00", "2026-03-03 10:00", participation: .declined),
            event("Offsite", "2026-03-03 00:00", "2026-03-04 00:00", allDay: true),
            event("Kept", "2026-03-03 09:15", "2026-03-03 09:45"),
        ])
        #expect(agenda.conflicts.isEmpty)
        #expect(agenda.allDayEvents.map(\.id) == ["Offsite"])
        #expect(agenda.entries.count == 3)
    }

    @Test("A task added from an event is not reported against its own event")
    func linkedTaskStandsInForEvent() {
        let meeting = event("Planning", "2026-03-03 14:00", "2026-03-03 15:00")
        var task = Fixture.task("Planning", day: day, start: 14 * 60, estimate: 60)
        task.calendarEventID = meeting.id
        let other = event("Interview", "2026-03-03 14:30", "2026-03-03 15:30")

        let agenda = builder().agenda(for: day, tasks: [task], events: [meeting, other])

        #expect(agenda.conflicts.count == 1)
        #expect(agenda.conflicts[0].first == .task(task))
        #expect(agenda.entries.first { $0.id == "event:Planning" }?.linkedTaskID == task.id)
    }

    @Test("Events crossing midnight are clipped to the day; other days' events are ignored")
    func clippingAndFiltering() {
        let agenda = builder().agenda(for: day, tasks: [], events: [
            event("Late", "2026-03-02 23:00", "2026-03-03 01:00"),
            event("Tomorrow", "2026-03-04 09:00", "2026-03-04 10:00"),
        ])
        #expect(agenda.entries.map(\.id) == ["event:Late"])
        #expect(agenda.entries[0].startMinutes == 0 && agenda.entries[0].endMinutes == 60)
    }

    @Test("Pending and tentative invitations are flagged")
    func invitations() {
        let agenda = builder().agenda(for: day, tasks: [], events: [
            event("Pending", "2026-03-03 09:00", "2026-03-03 09:30", participation: .pending),
            event("Maybe", "2026-03-03 11:00", "2026-03-03 11:30", participation: .tentative),
            event("Yes", "2026-03-03 13:00", "2026-03-03 13:30", participation: .accepted),
        ])
        #expect(Set(agenda.pendingInvitations.map(\.id)) == ["Pending", "Maybe"])
    }
}

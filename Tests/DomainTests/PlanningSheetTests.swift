import Foundation
import Testing
@testable import Domain

@Suite("Planning the day")
struct PlanningSheetTests {
    private let calendar = Fixture.calendar()

    @Test("Free gaps sit around busy time, merged and clipped to the window")
    func gaps() {
        let gaps = ScheduleGapFinder.gaps(
            busy: [(9 * 60, 10 * 60), (9 * 60 + 30, 10 * 60 + 30), (12 * 60, 13 * 60), (16 * 60 + 30, 19 * 60)],
            within: (9 * 60)..<(17 * 60),
            minimumLength: 30
        )
        #expect(gaps == [(10 * 60 + 30)..<(12 * 60), (13 * 60)..<(16 * 60 + 30)])
    }

    @Test("Short gaps are skipped; first fit respects 'not before'")
    func firstFit() {
        let busy = [(9 * 60, 9 * 60 + 50), (10 * 60, 11 * 60)]
        let window = (9 * 60)..<(17 * 60)
        // The 10-minute gap at 09:50 is too short for 30 minutes.
        #expect(ScheduleGapFinder.firstFit(duration: 30, busy: busy, within: window, notBefore: 9 * 60) == 11 * 60)
        #expect(ScheduleGapFinder.firstFit(duration: 30, busy: busy, within: window, notBefore: 14 * 60) == 14 * 60)
        #expect(ScheduleGapFinder.firstFit(duration: 600, busy: busy, within: window, notBefore: 9 * 60) == nil)
    }

    @Test("Busy time counts meetings and open timed tasks, never the task being placed")
    func busyIntervals() {
        let day = Fixture.day("2026-03-03", calendar: calendar)
        let placed = Fixture.task("Placed", day: day, start: 9 * 60, estimate: 60)
        let other = Fixture.task("Other", day: day, start: 13 * 60, estimate: 30)
        let meeting = CalendarEvent(
            id: "m", calendarID: "c", calendarTitle: "Work", title: "Meeting",
            start: Fixture.date("2026-03-03 11:00", calendar: calendar),
            end: Fixture.date("2026-03-03 12:00", calendar: calendar)
        )
        let declined = CalendarEvent(
            id: "d", calendarID: "c", calendarTitle: "Work", title: "Declined",
            start: Fixture.date("2026-03-03 15:00", calendar: calendar),
            end: Fixture.date("2026-03-03 16:00", calendar: calendar), participation: .declined
        )
        let agenda = DayAgendaBuilder(calendar: calendar, defaultEstimateMinutes: 30)
            .agenda(for: day, tasks: [placed, other], events: [meeting, declined])

        let busy = agenda.busyIntervals(excluding: placed.id).sorted { $0.start < $1.start }
        #expect(busy.map(\.start) == [11 * 60, 13 * 60])
    }

    @Test("Undated Backlog work gets its own bucket in today's proposal")
    func backlogBucket() {
        let now = Fixture.date("2026-03-03 08:00", calendar: calendar)
        let day = calendar.epochDay(for: now)
        let backlog = Fixture.task("Read RFC", priority: .low, status: .backlog)
        let high = Fixture.task("Hotfix", priority: .critical, status: .backlog)
        let later = Fixture.task("Later", priority: .low, status: .planned, day: day.adding(days: 3))

        let proposal = TodayPlanBuilder(settings: .default, calendar: calendar)
            .build(day: day, openTasks: [backlog, high, later], recommendations: [], now: now)

        #expect(proposal.highPriority.map(\.id) == [high.id])
        #expect(proposal.fromBacklog.map(\.id) == [backlog.id])
        #expect(proposal.suggestionCount == 2)
    }
}

@Suite("Backlog naming")
struct BacklogNamingTests {
    @Test("Backlog is stored under its old raw value, so existing data still decodes")
    func storedValueIsStable() throws {
        #expect(TaskStatus.backlog.rawValue == "inbox")
        #expect(TaskStatus(rawValue: "inbox") == .backlog)
        let decoded = try JSONDecoder().decode(TaskStatus.self, from: Data(#""inbox""#.utf8))
        #expect(decoded == .backlog)
    }
}

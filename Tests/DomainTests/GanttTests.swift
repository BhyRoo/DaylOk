import Foundation
import Testing
@testable import Domain

@Suite("Gantt rows and velocity")
struct GanttTests {
    private let calendar = Fixture.calendar()
    private var day: EpochDay { Fixture.day("2026-03-03", calendar: calendar) }

    private func at(_ time: String) -> Date { Fixture.date("2026-03-03 \(time)", calendar: calendar) }

    private func builder() -> DayGanttBuilder {
        DayGanttBuilder(calendar: calendar, defaultEstimateMinutes: 30)
    }

    @Test("Every task gets its own row, even when plans overlap")
    func oneRowPerTask() {
        let a = Fixture.task("A", day: day, start: 9 * 60, estimate: 60)
        let b = Fixture.task("B", day: day, start: 9 * 60 + 30, estimate: 30)
        let c = Fixture.task("C", day: day)
        let rows = builder().rows(day: day, tasks: [c, b, a], sessions: [:], now: at("08:00"))

        #expect(rows.map(\.task?.title) == ["A", "B", "C"])
        #expect(rows[0].planned == (9 * 60)..<(10 * 60))
        #expect(rows[0].hasConflict && rows[1].hasConflict && !rows[2].hasConflict)
        #expect(rows[2].planned == nil)
    }

    @Test("Actual is built from sessions: pauses are gaps, a running session reaches now")
    func actualSegments() {
        let task = Fixture.task("Write", status: .inProgress, day: day, start: 13 * 60, estimate: 60)
        let sessions = [
            WorkSession(taskID: task.id, startedAt: at("13:00"), endedAt: at("13:20")),
            WorkSession(taskID: task.id, startedAt: at("13:40"), endedAt: nil),
        ]
        let row = builder().rows(day: day, tasks: [task], sessions: [task.id: sessions], now: at("14:00"))[0]

        #expect(row.actual.map(\.start) == [13 * 60, 13 * 60 + 40])
        #expect(row.actual.map(\.end) == [13 * 60 + 20, 14 * 60])
        #expect(row.actual.last?.isRunning == true)
        #expect(row.actualMinutes == 40)
        #expect(abs(row.progress - 40.0 / 60.0) < 0.001)
        #expect(row.varianceMinutes == nil)
    }

    @Test("A completed task shows how much faster or slower it was than planned")
    func variance() {
        var fast = Fixture.task("Fast", day: day, start: 13 * 60, estimate: 30)
        fast.status = .completed
        var slow = Fixture.task("Slow", day: day, start: 14 * 60, estimate: 30)
        slow.status = .completed
        let sessions = [
            fast.id: [WorkSession(taskID: fast.id, startedAt: at("13:00"), endedAt: at("13:20"))],
            slow.id: [WorkSession(taskID: slow.id, startedAt: at("14:00"), endedAt: at("14:45"))],
        ]
        let rows = builder().rows(day: day, tasks: [fast, slow], sessions: sessions, now: at("16:00"))

        #expect(rows[0].varianceMinutes == -10)
        #expect(rows[1].varianceMinutes == 15)
        #expect(rows.filter { $0.progress == 1 }.count == 2)
        // Finished work no longer conflicts with anything.
        #expect(rows.filter(\.hasConflict).isEmpty)
    }

    @Test("Work from yesterday's session is clipped to the charted day")
    func clipping() {
        let task = Fixture.task("Long", status: .paused, day: day, estimate: 240)
        let session = WorkSession(
            taskID: task.id,
            startedAt: Fixture.date("2026-03-02 23:00", calendar: calendar),
            endedAt: at("01:00")
        )
        let row = builder().rows(day: day, tasks: [task], sessions: [task.id: [session]], now: at("09:00"))[0]
        #expect(row.actual.map(\.start) == [0])
        #expect(row.actual.map(\.end) == [60])
        #expect(row.actualMinutes == 120)
    }

    @Test("Meetings are rows of their own and clash with planned work")
    func meetingRows() {
        let task = Fixture.task("Deploy", day: day, start: 10 * 60, estimate: 60)
        let meeting = CalendarEvent(
            id: "m", calendarID: "c", calendarTitle: "Work", title: "Review",
            start: at("10:30"), end: at("11:00")
        )
        let rows = builder().rows(
            day: day, tasks: [task], sessions: [:],
            events: [(meeting, 10 * 60 + 30, 11 * 60)], now: at("08:00")
        )
        #expect(rows.map(\.id) == ["task:\(task.id.rawValue)", "event:m"])
        #expect(rows.filter(\.hasConflict).count == 2)
    }

    @Test("Velocity averages completed points over past working days")
    func velocity() {
        func done(_ points: Int, _ date: String) -> WorkTask {
            var task = Fixture.task("t", day: day, estimate: 30)
            task.status = .completed
            task.points = points
            task.completedAt = Fixture.date("\(date) 15:00", calendar: calendar)
            return task
        }
        // 2026-03-03 is a Tuesday; the previous working days are Mon 2, Fri 27 Feb, …
        let completed = [done(5, "2026-03-02"), done(3, "2026-02-27"), done(8, "2026-02-01"), done(2, "2026-03-03")]
        var open = Fixture.task("Open", day: day, estimate: 30)
        open.points = 3
        let planned = [open, completed[3]]

        let velocity = VelocityCalculator.velocity(
            day: day, completed: completed, planned: planned,
            settings: .default, calendar: calendar, window: 2
        )
        #expect(velocity.days == 2)
        #expect(velocity.pointsPerDay == 4)  // (5 + 3) / 2
        #expect(velocity.plannedToday == 5)
        #expect(velocity.completedToday == 2)
        #expect(abs(velocity.todayProgress - 0.4) < 0.001)
    }
}

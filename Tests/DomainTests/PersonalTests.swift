import Foundation
import Testing
@testable import Domain

@Suite("Habits")
struct HabitCalculatorTests {
    private let calculator = HabitCalculator(calendar: Fixture.calendar())
    // Monday 2026-03-02.
    private var monday: EpochDay { Fixture.calendar().epochDay(for: Fixture.date("2026-03-02 12:00", calendar: Fixture.calendar())) }

    private func statistics(_ schedule: Habit.Schedule, start: Int, checked: [Int], today: Int) -> HabitStatistics {
        calculator.statistics(
            for: Habit(title: "h", schedule: schedule, startDay: monday.adding(days: start)),
            checked: Set(checked.map { monday.adding(days: $0) }), today: monday.adding(days: today)
        )
    }

    @Test("Today never breaks a streak; a missed day does")
    func daily() {
        let every = Habit.Schedule.days(Set(Weekday.allCases))
        var result = statistics(every, start: 0, checked: [0, 1, 2], today: 3)
        #expect(result.currentStreak == 3)
        #expect(result.isDueToday && !result.isDoneToday)
        result = statistics(every, start: 0, checked: [0, 1, 2, 4], today: 5)
        #expect(result.currentStreak == 1)
        #expect(result.longestStreak == 3)
        #expect(result.doneThisMonth == 4 && result.expectedThisMonth == 6)
    }

    @Test("Days off are no gap, and an extra check on one counts")
    func workdays() {
        let result = statistics(.days(Weekday.workdays), start: 0, checked: [3, 4, 5, 7], today: 7)
        #expect(result.currentStreak == 4)
        #expect(statistics(.days(Weekday.workdays), start: 0, checked: [], today: 5).isDueToday == false)
    }

    @Test("A weekly habit counts weeks that reached the goal")
    func weekly() {
        let result = statistics(.weekly(times: 2), start: 0, checked: [0, 3, 8, 9, 14], today: 15)
        #expect(result.currentStreak == 2)
        #expect(result.doneThisWeek == 1)
        #expect(result.isDueToday)
        #expect(statistics(.weekly(times: 2), start: 0, checked: [0, 3, 8], today: 15).currentStreak == 0)
        #expect(!statistics(.weekly(times: 1), start: 0, checked: [0], today: 2).isDueToday)
    }

    @Test("Checks filled in before the start day count")
    func backfilled() {
        #expect(statistics(.days(Set(Weekday.allCases)), start: 3, checked: [1, 2, 3], today: 3).currentStreak == 3)
    }
}

@Suite("Insights")
struct WorkInsightsTests {
    private let calendar = Fixture.calendar()
    private func date(_ text: String) -> Date { Fixture.date(text, calendar: calendar) }

    @Test("Hours, overruns and delay reasons come from real records")
    func patterns() {
        let ops = TaskCategory(name: "Ops")
        var tasks: [WorkTask] = [], sessions: [WorkSession] = []
        for day in 2...4 {
            var task = WorkTask(title: "t\(day)", categoryID: ops.id, status: .completed, estimatedMinutes: 60)
            task.delayReason = day == 4 ? "Blocked" : " blocked"
            tasks.append(task)
            sessions.append(WorkSession(
                taskID: task.id, startedAt: date("2026-03-0\(day) 09:30"), endedAt: date("2026-03-0\(day) 11:15")
            ))
        }
        let result = WorkInsights.build(tasks: tasks, sessions: sessions, categories: [ops.id: ops], now: date("2026-03-05 09:00"), calendar: calendar)
        #expect(result.minutesByHour[9] == 90)
        #expect(result.minutesByHour[10] == 180)
        #expect(result.minutesByHour[11] == 45)
        #expect(result.bestHour == 9)
        #expect(result.overruns.map(\.name) == ["Ops"])
        #expect(result.overruns.first?.ratio == 1.75)
        #expect(result.delayReasons.map(\.count) == [3])
    }

    @Test("Actual time needs two samples and rounds to five minutes")
    func actualEstimate() {
        let tasks = (0..<3).map { _ in WorkTask(title: "Report", status: .completed) }
        #expect(ActualEstimate(similar: tasks, actual: [tasks[0].id: 50]) == nil)
        let estimate = ActualEstimate(similar: tasks, actual: [tasks[0].id: 70, tasks[1].id: 82, tasks[2].id: 200])
        #expect(estimate?.minutes == 80)
        #expect(estimate?.differs(from: 30) == true)
        #expect(estimate?.differs(from: 75) == false)
    }

    @Test("A day's load counts a meeting added as a task once")
    func load() {
        let day = calendar.epochDay(for: date("2026-03-02 12:00"))
        func event(_ id: String, _ start: String, hours: Double) -> CalendarEvent {
            CalendarEvent(id: id, calendarID: "c", calendarTitle: "", title: id, start: date(start), end: date(start).addingTimeInterval(hours * 3600))
        }
        let linked = WorkTask(title: "a", status: .planned, plannedDay: day, scheduledStartMinutes: 600, estimatedMinutes: 60, calendarEventID: "a")
        let done = WorkTask(title: "b", status: .completed, plannedDay: day, estimatedMinutes: 300)
        let agenda = DayAgendaBuilder(calendar: calendar, defaultEstimateMinutes: 30).agenda(
            for: day, tasks: [linked, done], events: [event("a", "2026-03-02 10:00", hours: 1), event("m", "2026-03-02 13:00", hours: 6)]
        )
        let hours = WorkingHours(startMinutes: 540, endMinutes: 1020)
        let load = DayLoad(agenda: agenda, hours: hours, isWorkingDay: true, defaultEstimate: 30)
        #expect(load.plannedMinutes == 7 * 60)
        #expect(load.level == .full)
        #expect(DayLoad(agenda: agenda, hours: hours, isWorkingDay: false, defaultEstimate: 30).level == .overloaded)
    }

    @Test("A project ignores cancelled work and is late only while open")
    func project() {
        let project = Project(title: "p", targetDay: EpochDay(10), createdAt: Date())
        let tasks = [WorkTask(title: "a", status: .completed), WorkTask(title: "b", status: .cancelled), WorkTask(title: "c", estimatedMinutes: 45)]
        let progress = ProjectProgress(project: project, tasks: tasks, defaultEstimate: 30, today: EpochDay(11))
        #expect(progress.done == 1 && progress.total == 2 && progress.remainingMinutes == 45 && progress.isLate)
        #expect(!ProjectProgress(project: project, tasks: [tasks[0]], defaultEstimate: 30, today: EpochDay(11)).isLate)
    }

    @Test("A focus session runs through work, break and end")
    func focus() {
        let session = FocusSession(taskID: TaskID(), title: "t", startedAt: date("2026-03-02 09:00"), focusMinutes: 25, breakMinutes: 5)
        #expect(session.phase(at: date("2026-03-02 09:24")) == .working(until: date("2026-03-02 09:25")))
        #expect(session.phase(at: date("2026-03-02 09:25")) == .onBreak(until: date("2026-03-02 09:30")))
        #expect(session.phase(at: date("2026-03-02 09:30")) == .over)
    }

    @Test("Turning the shortcut off survives saving; older settings get the default")
    func hotKeySetting() throws {
        var settings = AppSettings.default
        settings.quickAddHotKey = nil
        settings.focusMinutes = 50
        settings.appearance = .dark
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)) == .default)
    }
}

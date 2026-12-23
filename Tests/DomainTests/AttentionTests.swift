import Foundation
import Testing
@testable import Domain

@Suite("Reminder timing and the bell")
struct AttentionTests {
    private let calendar = Fixture.calendar()
    private func at(_ time: String) -> Date { Fixture.date("2026-03-02 \(time)", calendar: calendar) } // Monday
    private var today: EpochDay { calendar.epochDay(for: at("08:00")) }

    private func scheduled(_ time: Int, priority: Priority = .medium) -> WorkTask {
        var task = Fixture.task("Write report", priority: priority, day: today)
        task.status = .planned
        task.scheduledStartMinutes = time
        return task
    }

    private func items(
        _ tasks: [WorkTask], at now: Date, settings: AppSettings = .default,
        plan: DailyPlan? = nil, progress: [TaskID: WorkProgress] = [:], snoozed: [Reminder] = []
    ) -> [AttentionItem] {
        AttentionBuilder(settings: settings, calendar: calendar)
            .items(openTasks: tasks, plan: plan, progress: progress, snoozed: snoozed, now: now)
    }

    private var confirmed: DailyPlan { DailyPlan(day: today, capacityMinutes: 480, confirmedAt: at("08:00")) }

    @Test("Every minute in Settings moves its reminder")
    func minutesMatter() {
        var settings = AppSettings.default
        settings.startLeadMinutes = 7
        settings.missedStartDelayMinutes = 12
        settings.missedStartRepeatMinutes = 20
        let policy = ReminderPolicy(settings: settings, calendar: calendar)
        let reminders = policy.reminders(for: scheduled(10 * 60), now: at("08:00"))
        #expect(reminders.filter { $0.kind == .taskStart }.map(\.fireAt) == [at("09:53")])
        #expect(reminders.filter { $0.kind == .missedStart }.map(\.fireAt) == [at("10:12"), at("10:32")])

        settings.missedStartRepeatMinutes = 0
        let once = ReminderPolicy(settings: settings, calendar: calendar).reminders(for: scheduled(10 * 60), now: at("08:00"))
        #expect(once.count { $0.kind == .missedStart } == 1)
    }

    @Test("Started work gets no start or missed-start reminder")
    func startedIsQuiet() {
        var task = scheduled(10 * 60)
        task.status = .paused
        #expect(ReminderPolicy(settings: .default, calendar: calendar).reminders(for: task, now: at("08:00")).isEmpty)
    }

    @Test("Over estimate counts earlier sessions and only while running")
    func overEstimate() {
        var task = scheduled(9 * 60)
        task.estimatedMinutes = 60
        task.status = .inProgress
        let progress = WorkProgress(closedSeconds: 20 * 60, runningSince: at("11:00"))
        let policy = ReminderPolicy(settings: .default, calendar: calendar)
        #expect(policy.overEstimateAt(task, progress: progress) == at("11:40"))
        #expect(items([task], at: at("11:39"), plan: confirmed, progress: [task.id: progress]).isEmpty)
        #expect(items([task], at: at("11:41"), plan: confirmed, progress: [task.id: progress]).map(\.kind) == [.overEstimate])
        task.status = .paused
        #expect(policy.overEstimateAt(task, progress: progress) == nil)
    }

    @Test("Planning follows the day's own hours, repeats, and stops once confirmed")
    func planning() {
        var late = DailyPlan(day: today, capacityMinutes: 480)
        late.setWorkingHours(WorkingHours(startMinutes: 600, endMinutes: 1080), settings: .default)
        let policy = ReminderPolicy(settings: .default, calendar: calendar)
        func planning(_ plan: DailyPlan) -> [Date] {
            policy.routineReminders(from: at("07:00"), days: 1, plans: [today: plan])
                .filter { $0.kind == .morningPlanning }.map(\.fireAt)
        }
        #expect(planning(late) == [at("10:00"), at("10:30"), at("11:00")])
        #expect(planning(confirmed).isEmpty)
        #expect(items([], at: at("09:30"), plan: late).isEmpty)
        #expect(items([], at: at("10:05"), plan: late).map(\.kind) == [.confirmPlan])
    }

    @Test("A task moves from due to missed, one entry at a time")
    func oneEntryPerTask() {
        let task = scheduled(10 * 60, priority: .high)
        #expect(items([task], at: at("09:50"), plan: confirmed).isEmpty)
        #expect(items([task], at: at("09:56"), plan: confirmed).map(\.kind) == [.startDue])
        #expect(items([task], at: at("10:15"), plan: confirmed).map(\.kind) == [.missedStart])
    }

    @Test("To plan today lists today only")
    func onlyToday() {
        var untimed = Fixture.task("Untimed", day: today)
        untimed.status = .planned
        var tomorrow = untimed
        tomorrow.id = TaskID()
        tomorrow.plannedDay = today.adding(days: 1)
        let dueToday = Fixture.task("Due today", due: at("23:00"))
        let dueLater = Fixture.task("Due later", due: at("12:00").addingTimeInterval(3 * 86_400))
        let found = items([untimed, tomorrow, dueToday, dueLater], at: at("09:30"), plan: confirmed)
        #expect(Set(found.map(\.kind)) == [.needsTime, .backlogDueToday])
        #expect(found.count == 2)
    }

    @Test("Snoozed entries stay away until the snooze ends")
    func snoozed() {
        let task = scheduled(9 * 60)
        let snooze = Reminder.snooze(.missedStart, taskID: task.id, until: at("09:40"))
        #expect(items([task], at: at("09:30"), plan: confirmed, snoozed: [snooze]).isEmpty)
        #expect(items([task], at: at("09:41"), plan: confirmed, snoozed: [snooze]).count == 1)
    }
}

@Suite("Backup schedule")
struct BackupScheduleTests {
    private let calendar = Fixture.calendar()
    private func at(_ time: String) -> Date { Fixture.date(time, calendar: calendar) }

    private func schedule(_ change: (inout BackupPreferences) -> Void = { _ in }) -> BackupSchedule {
        var settings = AppSettings.default // the workday ends at 17:00
        settings.backup.isEnabled = true
        change(&settings.backup)
        return BackupSchedule(settings: settings, calendar: calendar)
    }

    @Test("Off means off, and so does manual")
    func offByDefault() {
        #expect(!BackupPreferences().isEnabled)
        #expect(!schedule { $0.isEnabled = false }.isDue(now: at("2026-03-02 18:00"), lastBackup: nil))
        #expect(!schedule { $0.frequency = .manual }.isDue(now: at("2026-03-02 18:00"), lastBackup: nil))
    }

    @Test("Daily: once after the end of the workday, caught up after a day off")
    func daily() {
        let last = at("2026-03-02 17:01")
        #expect(schedule().isDue(now: at("2026-03-02 09:00"), lastBackup: nil))
        #expect(!schedule().isDue(now: at("2026-03-03 16:59"), lastBackup: last))
        #expect(schedule().isDue(now: at("2026-03-03 17:00"), lastBackup: last))
        #expect(schedule().isDue(now: at("2026-03-05 08:00"), lastBackup: last))
    }

    @Test("Weekly waits seven days")
    func weekly() {
        let weekly = schedule { $0.frequency = .weekly }
        #expect(!weekly.isDue(now: at("2026-03-08 18:00"), lastBackup: at("2026-03-02 17:01")))
        #expect(weekly.isDue(now: at("2026-03-09 18:00"), lastBackup: at("2026-03-02 17:01")))
    }

    @Test("Old copies go, the newest always stays")
    func retention() {
        let copies = ["2026-01-01", "2026-02-10", "2026-03-01"].map {
            BackupSchedule.Copy(id: $0, createdAt: at("\($0) 17:00"), bytes: 100_000_000)
        }
        let now = at("2026-03-02 18:00")
        #expect(schedule().expired(copies, now: now).map(\.id) == ["2026-01-01"])
        #expect(schedule { $0.retentionDays = nil }.expired(copies, now: now).isEmpty)
        #expect(schedule { $0.maxMegabytes = 200 }.expired(copies, now: now).map(\.id) == ["2026-01-01"])
        // Even a single copy over the limit is kept.
        #expect(schedule { $0.maxMegabytes = 50 }.expired(copies, now: now).map(\.id) == ["2026-02-10", "2026-01-01"])
        #expect(schedule().expired([copies[0]], now: now).isEmpty)
    }

    @Test("“Forever” survives saving; a missing key takes the default")
    func coding() throws {
        var preferences = BackupPreferences()
        preferences.retentionDays = nil
        let data = try JSONEncoder().encode(preferences)
        #expect(try JSONDecoder().decode(BackupPreferences.self, from: data).retentionDays == nil)
        #expect(try JSONDecoder().decode(BackupPreferences.self, from: Data("{}".utf8)).retentionDays == 30)
    }
}

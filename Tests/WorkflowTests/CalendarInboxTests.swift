import Foundation
import Testing
@testable import Domain
@testable import Services

@Suite("Calendar inbox and quiet reminders")
struct CalendarInboxTests {
    private struct World {
        var environment: AppEnvironment
        var clock: MutableClock
        var notifications: RecordingNotificationService
        var source: StaticCalendarSource
    }

    private func makeWorld(_ events: [CalendarEvent] = [], change: (inout AppSettings) -> Void = { _ in }) async throws -> World {
        var settings = AppSettings.default
        settings.calendarSyncEnabled = true
        change(&settings)
        let clock = MutableClock(now: TestSupport.date("2026-03-02 08:00"), calendar: TestSupport.calendar)
        let notifications = RecordingNotificationService()
        let source = StaticCalendarSource(events: events, calendars: [
            CalendarInfo(id: "work", title: "Work", colorHex: "#0A84FF", sourceTitle: ""),
        ])
        let environment = try await AppEnvironment.inMemory(
            timeSource: clock, settings: settings, notifications: notifications, calendarSource: source
        )
        await environment.performStartupMaintenance()
        return World(environment: environment, clock: clock, notifications: notifications, source: source)
    }

    private func event(_ id: String, _ start: String, notes: String? = nil) -> CalendarEvent {
        CalendarEvent(id: id, calendarID: "work", calendarTitle: "Work", title: id, start: TestSupport.date(start),
                      end: TestSupport.date(start).addingTimeInterval(1800), notes: notes)
    }

    private func pending(_ world: World, _ prefix: String) -> [NotificationRequest] {
        world.notifications.pending.filter { $0.identifier.hasPrefix(prefix) }
    }

    @Test("Changes close together become one notification; opening the bell cancels it")
    func combined() async throws {
        let world = try await makeWorld([event("Old", "2026-03-03 10:00")])
        #expect(try await world.environment.calendarInbox.items().isEmpty)
        world.source.events.append(event("One", "2026-03-02 13:00"))
        await world.environment.calendarDidChange()
        world.clock.advance(minutes: 2)
        world.source.events += [event("Two", "2026-03-02 13:15"), event("Three", "2026-03-04 13:00")]
        await world.environment.calendarDidChange()

        let announced = pending(world, "calendar-incoming")
        #expect(announced.count == 1)
        #expect(announced.first?.fireAt == TestSupport.date("2026-03-02 08:05"))
        #expect(announced.first?.body == "3 new events · 2 conflicts today")
        // A rebuild (any settings change) must not lose it.
        await world.environment.reminders.rebuildAll()
        #expect(pending(world, "calendar-incoming").count == 1)
        await world.environment.calendarInbox.listOpened()
        #expect(pending(world, "calendar-incoming").isEmpty)
    }

    @Test("Ignore and add both clear a line; the event stays in Upcoming")
    func ignoreAndAdd() async throws {
        let world = try await makeWorld()
        world.source.events = [event("One", "2026-03-03 13:00"), event("Two", "2026-03-04 13:00")]
        await world.environment.calendarDidChange()
        let items = try await world.environment.calendarInbox.items()
        #expect(items.map(\.event?.title) == ["One", "Two"])
        try await world.environment.calendarInbox.dismiss(items[0])
        _ = try await world.environment.tasks.addCalendarEvent(try #require(items[1].event))
        #expect(try await world.environment.calendarInbox.items().isEmpty)
        await world.environment.calendarDidChange()
        #expect(try await world.environment.calendarInbox.items().isEmpty)
        let day = world.clock.today.adding(days: 1)
        #expect(try await world.environment.calendar.events(in: day...day).count == 1)
    }

    @Test("Meeting reminders follow the calendar, and carry Join only with a link")
    func meetings() async throws {
        let world = try await makeWorld([
            event("Sync", "2026-03-02 10:00", notes: "https://meet.google.com/abc-defg-hij"), event("Lunch", "2026-03-02 12:00"),
        ])
        #expect(pending(world, "meeting-").map(\.category) == [.meeting, .meetingWithoutLink])
        #expect(pending(world, "meeting-").first?.fireAt == TestSupport.date("2026-03-02 09:50"))

        world.source.events[0].start = TestSupport.date("2026-03-02 11:00")
        world.source.events[0].end = TestSupport.date("2026-03-02 11:30")
        world.source.events.removeLast()
        await world.environment.calendarDidChange()
        #expect(pending(world, "meeting-").map(\.fireAt) == [TestSupport.date("2026-03-02 10:50")])

        await world.environment.reminders.snoozeMeeting("Sync")
        #expect(pending(world, "meetingsnooze-").count == 1)
        world.source.events = []
        await world.environment.calendarDidChange()
        #expect(pending(world, "meeting").isEmpty)
        #expect(try await world.environment.calendarInbox.items().allSatisfy { $0.kind == .cancelled && $0.event != nil })
    }

    @Test("A forgotten timer is reported at the end of today's own hours")
    func leftRunning() async throws {
        let world = try await makeWorld()
        let task = try await world.environment.tasks.quickCapture("Deep work today")
        _ = try await world.environment.tasks.start(task.id)
        func fireAt() -> Date? { world.notifications.pending.first { $0.kind == .leftRunning }?.fireAt }
        #expect(fireAt() == TestSupport.date("2026-03-02 17:00"))
        _ = try await world.environment.planning.setWorkingHours(
            WorkingHours(startMinutes: 600, endMinutes: 18 * 60, overtimeMinutes: 60), for: world.clock.today
        )
        #expect(fireAt() == TestSupport.date("2026-03-02 19:00"))
        // The review follows the same hours.
        #expect(world.notifications.pending.first { $0.kind == .dailyReview }?.fireAt == TestSupport.date("2026-03-02 18:00"))
        world.clock.set("2026-03-02 19:30")
        #expect(try await world.environment.attention.items().contains { $0.kind == .leftRunning })
        _ = try await world.environment.tasks.pause(task.id)
        #expect(fireAt() == nil)
    }

    @Test("A pause holds reminders back and reports them once it ends")
    func pause() async throws {
        let world = try await makeWorld()
        let task = try await world.environment.tasks.quickCapture("Call today at 08:30")
        #expect(world.notifications.pending.contains { $0.taskID == task.id && $0.kind == .taskStart })
        try await world.environment.pauseReminders(minutes: 60)
        #expect(!world.notifications.pending.contains { $0.fireAt < TestSupport.date("2026-03-02 09:00") })
        world.clock.set("2026-03-02 09:01")
        try await world.environment.resumeReminders()
        #expect(world.environment.settings.pause == nil)
        #expect(pending(world, "digest-").first?.title == "1 reminder while reminders were paused")
    }

    @Test("Quiet hours silence evening reminders but not a snooze")
    func quietHours() async throws {
        let world = try await makeWorld { $0.quietOutsideWorkingHours = true }
        let evening = try await world.environment.tasks.quickCapture("Evening today at 20:00")
        let noon = try await world.environment.tasks.quickCapture("Noon today at 12:00")
        #expect(!world.notifications.pending.contains { $0.taskID == evening.id })
        #expect(world.notifications.pending.contains { $0.taskID == noon.id })
        world.clock.set("2026-03-02 20:15")
        try await world.environment.reminders.snooze(.missedStart, taskID: evening.id)
        #expect(world.notifications.pending.contains { $0.taskID == evening.id })
    }

    @Test("An old fixed review time keeps its distance to the end of the day")
    func legacyReviewTime() throws {
        let old = Data(#"{"workdayEndMinutes":1080,"dailyReviewMinutes":1050}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: old)
        #expect(settings.reviewLeadMinutes == 30)
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }
}

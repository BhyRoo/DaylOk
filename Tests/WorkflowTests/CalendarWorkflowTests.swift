import Foundation
import Testing
@testable import Domain
@testable import Persistence
@testable import Services

@Suite("Calendar sync")
struct CalendarWorkflowTests {
    private func makeEnvironment(
        events: (MutableClock) -> [CalendarEvent],
        access: CalendarAccess = .granted,
        syncEnabled: Bool = true
    ) async throws -> (AppEnvironment, MutableClock, StaticCalendarSource) {
        let clock = MutableClock(now: TestSupport.date("2026-03-02 08:30"), calendar: TestSupport.calendar)
        let source = StaticCalendarSource(events: events(clock), access: access)
        var settings = AppSettings.default
        settings.calendarSyncEnabled = syncEnabled
        let environment = try await AppEnvironment.inMemory(timeSource: clock, settings: settings, calendarSource: source)
        return (environment, clock, source)
    }

    private static func meeting(
        _ id: String, _ start: String, minutes: Int, calendarID: String = "work",
        participation: CalendarEvent.Participation = .pending
    ) -> CalendarEvent {
        let date = TestSupport.date(start)
        return CalendarEvent(
            id: id, calendarID: calendarID, calendarTitle: calendarID.capitalized, title: "Meeting \(id)",
            start: date, end: date.addingTimeInterval(Double(minutes) * 60),
            location: "Room 1", organizer: "Dana", participation: participation
        )
    }

    @Test("Events appear next to tasks, and a clash with planned work is reported")
    func agendaShowsEventsAndConflicts() async throws {
        let (environment, clock, _) = try await makeEnvironment { _ in
            [Self.meeting("review", "2026-03-02 10:30", minutes: 60)]
        }
        _ = try await environment.tasks.quickCapture("Deploy payment service today at 10:00 ~1h")

        let agenda = try #require(try await environment.calendar.agendas(in: clock.today...clock.today).first)

        #expect(agenda.events.map(\.id) == ["review"])
        #expect(agenda.tasks.count == 1)
        #expect(agenda.conflicts.count == 1)
        #expect(agenda.pendingInvitations.map(\.id) == ["review"])
    }

    @Test("No events are read while sync is off or access is missing")
    func syncOffOrNoAccess() async throws {
        let (off, offClock, _) = try await makeEnvironment(events: { _ in [Self.meeting("a", "2026-03-02 10:00", minutes: 30)] }, syncEnabled: false)
        #expect(try await off.calendar.events(in: offClock.today...offClock.today).isEmpty)

        let (denied, deniedClock, _) = try await makeEnvironment(events: { _ in [Self.meeting("a", "2026-03-02 10:00", minutes: 30)] }, access: .denied)
        #expect(try await denied.calendar.events(in: deniedClock.today...deniedClock.today).isEmpty)
        #expect(await denied.calendar.isActive() == false)
    }

    @Test("Hidden calendars are left out")
    func hiddenCalendars() async throws {
        let (environment, clock, _) = try await makeEnvironment { _ in
            [
                Self.meeting("work", "2026-03-02 10:00", minutes: 30, calendarID: "work"),
                Self.meeting("home", "2026-03-02 18:00", minutes: 30, calendarID: "home"),
            ]
        }
        var settings = environment.settings
        settings.hiddenCalendarIDs = ["home"]
        try await environment.updateSettings(settings)

        #expect(try await environment.calendar.events(in: clock.today...clock.today).map(\.id) == ["work"])
    }

    @Test("Connecting asks for access once and then shows events")
    func connectRequestsAccess() async throws {
        let (environment, _, _) = try await makeEnvironment(events: { _ in [] }, access: .notDetermined)
        #expect(await environment.calendar.access() == .notDetermined)
        #expect(try await environment.calendar.requestAccess() == .granted)
        #expect(await environment.calendar.isActive())
    }

    @Test("Adding an event makes a planned Meeting task at the event's time, once")
    func addEventAsTask() async throws {
        let (environment, clock, _) = try await makeEnvironment { _ in
            [Self.meeting("planning", "2026-03-03 14:00", minutes: 45)]
        }
        let event = try #require(try await environment.calendar.events(in: clock.today...clock.today.adding(days: 1)).first)

        let task = try await environment.tasks.addCalendarEvent(event)

        #expect(task.title == "Meeting planning")
        #expect(task.status == .planned)
        #expect(task.plannedDay == clock.today.adding(days: 1))
        #expect(task.scheduledStartMinutes == 14 * 60)
        #expect(task.estimatedMinutes == 45)
        #expect(task.categoryNameSnapshot == "Meeting")
        #expect(task.priority == .high)  // unanswered invitation
        #expect(task.details.contains("Room 1"))
        #expect(task.calendarEventID == "planning")

        // Adding it again does not duplicate.
        #expect(try await environment.tasks.addCalendarEvent(event).id == task.id)
        #expect(try await environment.planning.tasks(on: clock.today.adding(days: 1)).count == 1)

        // The calendar shows the event as added, and it does not clash with itself.
        let day = clock.today.adding(days: 1)
        let agenda = try #require(try await environment.calendar.agendas(in: day...day).first)
        #expect(agenda.entries.first { $0.id == "event:planning" }?.linkedTaskID == task.id)
        #expect(agenda.conflicts.isEmpty)
    }

    @Test("The task ↔ event link survives storage")
    func linkIsStored() async throws {
        let stack = try await DatabaseStack.inMemory()
        let task = WorkTask(title: "Linked", calendarEventID: "abc@123")
        try await stack.tasks.save(task)
        #expect(try await stack.tasks.task(id: task.id)?.calendarEventID == "abc@123")
        #expect(try await stack.tasks.tasks(matching: TaskQuery(calendarEventIDs: ["abc@123"])).map(\.id) == [task.id])
        #expect(try await stack.tasks.tasks(matching: TaskQuery(calendarEventIDs: [])).isEmpty)
    }
}

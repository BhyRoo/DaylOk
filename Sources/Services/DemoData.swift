import Foundation
import Domain

/// Generates a realistic few weeks of work.
///
/// Used by the snapshot tool and available behind a menu item so a new user
/// can see what a populated Kynora looks like before committing their own data.
///
/// Every task and standalone note it creates is recorded in a small manifest
/// file (never in the database — this is purely a local bookkeeping detail,
/// not domain data), so the same action that loaded the sample data can
/// remove exactly that and nothing else, leaving the user's own records
/// untouched. Loading again first removes whatever sample data is already
/// there, so clicking "Load sample data" twice can never pile up duplicates.
public struct DemoData: Sendable {
    public struct Manifest: Codable, Sendable {
        public var taskIDs: [TaskID]
        public var noteIDs: [NoteID]
        // Missing in manifests written by older versions.
        public var habitIDs: [HabitID]?
        public var projectIDs: [ProjectID]?
    }

    public init() {}

    /// Lives next to that environment's attachment files — the real
    /// Application Support folder for a live app, a throwaway per-test
    /// temporary directory for `AppEnvironment.inMemory()`. Keeping it
    /// environment-scoped (rather than a single hardcoded OS-wide path)
    /// means a test run can never read, overwrite or delete the manifest —
    /// or the sample data it describes — of the real app on this machine.
    public static func manifestURL(for environment: AppEnvironment) -> URL {
        environment.attachments.rootDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("demo-data-manifest.json")
    }

    public static func isLoaded(in environment: AppEnvironment) -> Bool {
        FileManager.default.fileExists(atPath: manifestURL(for: environment).path)
    }

    /// How many tasks in this database came from the sample data.
    public static func taskCount(in environment: AppEnvironment) async throws -> Int {
        guard let manifest = loadManifest(environment) else { return 0 }
        return try await environment.stack.tasks.tasks(ids: manifest.taskIDs).count
    }

    private static func loadManifest(_ environment: AppEnvironment) -> Manifest? {
        guard let data = try? Data(contentsOf: manifestURL(for: environment)) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }

    private static func saveManifest(_ manifest: Manifest, _ environment: AppEnvironment) throws {
        let url = manifestURL(for: environment)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: url, options: .atomic)
    }

    /// Removes exactly the tasks (and, with them, their sessions, events,
    /// reminders and attachments) and standalone notes a previous `seed`
    /// created. Safe to call even if nothing was ever loaded.
    public func removeSampleData(from environment: AppEnvironment) async throws {
        guard let manifest = Self.loadManifest(environment) else { return }
        for taskID in manifest.taskIDs {
            try? await environment.tasks.delete(taskID)
        }
        for noteID in manifest.noteIDs {
            try? await environment.stack.notes.delete(id: noteID)
        }
        for habitID in manifest.habitIDs ?? [] { try? await environment.habits.delete(habitID) }
        for projectID in manifest.projectIDs ?? [] { try? await environment.projects.delete(projectID) }
        try? FileManager.default.removeItem(at: Self.manifestURL(for: environment))
    }

    @discardableResult
    public func seed(into environment: AppEnvironment) async throws -> Manifest {
        // Reseeding is idempotent: whatever sample data is already there goes
        // first, so this never doubles up "Database health check" and friends.
        try await removeSampleData(from: environment)

        let calendar = environment.timeSource.calendar
        let today = environment.timeSource.today
        let categories = try await environment.stack.categories.all(includeArchived: false)

        func category(_ name: String) -> CategoryID? {
            categories.first { $0.name == name }?.id
        }
        func name(_ id: CategoryID?) -> String? {
            categories.first { $0.id == id }?.name
        }

        var tasks: [WorkTask] = []
        var sessions: [WorkSession] = []
        var events: [TaskEvent] = []
        var notes: [Note] = []

        // A recurring health check across the last three weeks of weekdays.
        for offset in stride(from: -21, through: -1, by: 1) {
            let day = today.adding(days: offset)
            guard !calendar.isWeekend(day: day) else { continue }
            let start = calendar.date(day: day, minutesFromMidnight: 9 * 60)
            var task = WorkTask(
                title: "Database health check",
                details: "Primary plus both replicas, lag and disk",
                categoryID: category("Infrastructure"),
                categoryNameSnapshot: name(category("Infrastructure")),
                priority: .medium,
                status: .completed,
                plannedDay: day,
                scheduledStartMinutes: 9 * 60,
                estimatedMinutes: 15,
                createdAt: start,
                updatedAt: start,
                completedAt: start.addingTimeInterval(960)
            )
            task.completionPercent = 100
            tasks.append(task)
            sessions.append(WorkSession(taskID: task.id, startedAt: start, endedAt: start.addingTimeInterval(960)))
            events.append(TaskEvent(taskID: task.id, kind: .created, at: start, toStatus: .planned))
        }

        // A varied backlog of completed work over the last fortnight.
        let completedSpecs: [(String, String, Priority, Int)] = [
            ("Deploy payment service v2.4", "DevOps", .high, 90),
            ("Review pull requests", "Development", .medium, 45),
            ("Investigate checkout latency", "Troubleshooting", .critical, 120),
            ("Sprint planning", "Meeting", .medium, 60),
            ("Update runbook for failover", "Documentation", .low, 40),
            ("Rotate service credentials", "Maintenance", .high, 30),
            ("Evaluate queue alternatives", "Research", .low, 90),
            ("Weekly backup verification", "Infrastructure", .medium, 25),
            ("Grafana alert tuning", "Monitoring", .medium, 50),
            ("Monthly access review", "Administration", .medium, 60),
        ]
        for (index, spec) in completedSpecs.enumerated() {
            let day = today.adding(days: -((index % 12) + 1))
            let start = calendar.date(day: day, minutesFromMidnight: 10 * 60 + (index % 5) * 70)
            var task = WorkTask(
                title: spec.0,
                categoryID: category(spec.1),
                categoryNameSnapshot: spec.1,
                priority: spec.2,
                status: .completed,
                plannedDay: day,
                estimatedMinutes: spec.3,
                createdAt: start,
                updatedAt: start,
                completedAt: start.addingTimeInterval(Double(spec.3) * 60 * 1.1)
            )
            task.completionPercent = 100
            tasks.append(task)
            sessions.append(
                WorkSession(
                    taskID: task.id,
                    startedAt: start,
                    endedAt: start.addingTimeInterval(Double(spec.3) * 60 * 1.1)
                )
            )
        }

        // Today's plan.
        let todaySpecs: [(String, String, Priority, Int, Int?, TaskStatus)] = [
            ("Standup", "Meeting", .medium, 15, 9 * 60, .completed),
            ("Restore staging from backup", "Infrastructure", .critical, 120, 9 * 60 + 30, .inProgress),
            ("Fix failing integration tests", "Development", .high, 90, 11 * 60, .planned), // overlaps "Restore staging" by 30m — demonstrates the conflict highlight
            ("Review incident postmortem", "Documentation", .medium, 45, 14 * 60, .planned),
            ("Tidy up monitoring dashboards", "Monitoring", .low, 30, nil, .planned),
        ]
        for (index, spec) in todaySpecs.enumerated() {
            let start = spec.4.map { calendar.date(day: today, minutesFromMidnight: $0) }
                ?? calendar.date(day: today, minutesFromMidnight: 16 * 60)
            var task = WorkTask(
                title: spec.0,
                categoryID: category(spec.1),
                categoryNameSnapshot: spec.1,
                priority: spec.2,
                status: spec.5,
                plannedDay: today,
                scheduledStartMinutes: spec.4,
                estimatedMinutes: spec.3,
                planOrder: index,
                createdAt: calendar.date(day: today, minutesFromMidnight: 8 * 60),
                updatedAt: start,
                completedAt: spec.5 == .completed ? start.addingTimeInterval(900) : nil
            )
            if spec.5 == .completed { task.completionPercent = 100 }
            if spec.5 == .inProgress {
                task.completionPercent = 40
                sessions.append(WorkSession(taskID: task.id, startedAt: start))
                notes.append(
                    Note(
                        taskID: task.id,
                        day: today,
                        kind: .progress,
                        body: "Snapshot restored; replaying WAL now.",
                        createdAt: start.addingTimeInterval(1800)
                    )
                )
            }
            tasks.append(task)
            events.append(
                TaskEvent(taskID: task.id, kind: .created, at: task.createdAt, toStatus: .planned)
            )
        }

        // Work that slipped, with a reason — this is what the review screen is for.
        var slipped = WorkTask(
            title: "Finish Q1 capacity report",
            details: "Needs the storage figures from infrastructure",
            categoryID: category("Administration"),
            categoryNameSnapshot: "Administration",
            priority: .high,
            status: .paused,
            plannedDay: today.adding(days: -1),
            dueAt: calendar.date(day: today, minutesFromMidnight: 12 * 60),
            estimatedMinutes: 120,
            createdAt: calendar.date(day: today.adding(days: -3), minutesFromMidnight: 9 * 60),
            updatedAt: calendar.date(day: today.adding(days: -1), minutesFromMidnight: 15 * 60)
        )
        slipped.completionPercent = 55
        slipped.carriedOverCount = 2
        slipped.delayReason = "Waiting on storage numbers"
        tasks.append(slipped)
        sessions.append(
            WorkSession(
                taskID: slipped.id,
                startedAt: calendar.date(day: today.adding(days: -1), minutesFromMidnight: 13 * 60),
                endedAt: calendar.date(day: today.adding(days: -1), minutesFromMidnight: 14 * 60)
            )
        )

        // Backlog: captured, not yet scheduled.
        for spec in [
            ("Try the new tracing exporter", "Research", Priority.low),
            ("Ask vendor about licence renewal", "Administration", Priority.medium),
            ("Draft onboarding checklist", "Documentation", Priority.low),
        ] {
            tasks.append(
                WorkTask(
                    title: spec.0,
                    categoryID: category(spec.1),
                    categoryNameSnapshot: spec.1,
                    priority: spec.2,
                    status: .backlog,
                    createdAt: calendar.date(day: today, minutesFromMidnight: 8 * 60 + 20)
                )
            )
        }

        // Upcoming scheduled work.
        for offset in 1...6 {
            let day = today.adding(days: offset)
            guard !calendar.isWeekend(day: day) else { continue }
            tasks.append(
                WorkTask(
                    title: offset % 2 == 0 ? "Pair review on billing refactor" : "Capacity planning follow-up",
                    categoryID: category(offset % 2 == 0 ? "Development" : "Infrastructure"),
                    categoryNameSnapshot: offset % 2 == 0 ? "Development" : "Infrastructure",
                    priority: offset == 2 ? .high : .medium,
                    status: .planned,
                    plannedDay: day,
                    estimatedMinutes: 60,
                    createdAt: calendar.date(day: today, minutesFromMidnight: 8 * 60)
                )
            )
        }

        notes.append(
            Note(
                day: today.adding(days: -1),
                kind: .dailySummary,
                body: "Good day overall — the capacity report is the only thing still open.",
                createdAt: calendar.date(day: today.adding(days: -1), minutesFromMidnight: 17 * 60)
            )
        )
        notes.append(
            Note(
                day: today.adding(days: -1),
                kind: .blocker,
                body: "Storage figures still outstanding from the infrastructure team.",
                createdAt: calendar.date(day: today.adding(days: -1), minutesFromMidnight: 17 * 60)
            )
        )

        // Story points on every sample task, so velocity has a history.
        let samplePoints = [1, 2, 3, 5, 2, 3, 1, 8]
        for index in tasks.indices {
            tasks[index].points = samplePoints[index % samplePoints.count]
        }

        // A couple of deleted tasks, so the Trash has something to show.
        let trashedSpecs: [(String, String, Int)] = [
            ("Old VPN migration notes", "Documentation", 3),
            ("Duplicate: review pull requests", "Development", 12),
        ]
        for spec in trashedSpecs {
            let deletedAt = environment.timeSource.now.addingTimeInterval(-Double(spec.2) * 86_400)
            tasks.append(WorkTask(
                title: spec.0,
                categoryID: category(spec.1),
                categoryNameSnapshot: spec.1,
                priority: .low,
                status: .backlog,
                createdAt: deletedAt.addingTimeInterval(-86_400),
                updatedAt: deletedAt,
                deletedAt: deletedAt
            ))
        }

        let now = environment.timeSource.now
        let project = Project(
            title: "Billing refactor", details: "One billing path for every plan, with tests",
            targetDay: today.adding(days: 21), createdAt: now
        )
        var extras = ChangeSet()
        for index in tasks.indices where ["Development", "DevOps"].contains(tasks[index].categoryNameSnapshot) && tasks[index].deletedAt == nil {
            tasks[index].projectID = project.id
        }
        if let index = tasks.firstIndex(where: { $0.title == "Restore staging from backup" }) {
            let steps = ["Find the latest backup", "Restore to a scratch server", "Compare row counts", "Switch staging over", "Tell the team"]
            extras.checklist = steps.enumerated().map { offset, title in
                ChecklistItem(taskID: tasks[index].id, title: title, position: offset, createdAt: now, doneAt: offset < 2 ? now : nil)
            }
            tasks[index].completionPercent = 40
        }
        let read = Habit(title: "Read 20 pages", symbolName: "book", colorHex: "#5E5CE6", startDay: today.adding(days: -20))
        let run = Habit(title: "Workout", symbolName: "figure.run", colorHex: "#FF375F", schedule: .weekly(times: 3), position: 1, startDay: today.adding(days: -20))
        let inbox = Habit(title: "Clear the inbox", symbolName: "drop", colorHex: "#30B0C7", schedule: .days(Weekday.workdays), position: 2, startDay: today.adding(days: -20))
        extras.habits = [read, run, inbox]
        extras.habitChecks = (0...20).flatMap { back -> [HabitCheck] in
            let day = today.adding(days: -back)
            return [
                back != 9 ? HabitCheck(habitID: read.id, day: day) : nil,
                back % 2 == 1 ? HabitCheck(habitID: run.id, day: day) : nil,
                back > 0 && back != 4 && !calendar.isWeekend(day: day) ? HabitCheck(habitID: inbox.id, day: day) : nil,
            ].compactMap(\.self)
        }

        try await environment.projects.save(project)
        try await environment.stack.writer.commit(
            tasks: tasks,
            events: events,
            sessions: sessions,
            notes: notes,
            plans: [
                DailyPlan(
                    day: today,
                    capacityMinutes: environment.settings.dailyCapacityMinutes,
                    confirmedAt: calendar.date(day: today, minutesFromMidnight: 8 * 60 + 40)
                ),
                DailyPlan(
                    day: today.adding(days: -1),
                    capacityMinutes: environment.settings.dailyCapacityMinutes,
                    confirmedAt: calendar.date(day: today.adding(days: -1), minutesFromMidnight: 9 * 60),
                    reviewedAt: calendar.date(day: today.adding(days: -1), minutesFromMidnight: 17 * 60),
                    summary: "Good day overall — the capacity report is the only thing still open.",
                    blockers: "Storage figures outstanding"
                ),
            ]
        )

        try await environment.stack.writer.commit(extras)

        // Notes attached to a task aren't cascade-deleted by the schema (only
        // sessions, events and reminders are), so every note created above —
        // task-attached or standalone — is tracked here, not just the
        // standalone ones, so `removeSampleData` can clean up completely.
        let manifest = Manifest(
            taskIDs: tasks.map(\.id), noteIDs: notes.map(\.id), habitIDs: extras.habits.map(\.id), projectIDs: [project.id]
        )
        try Self.saveManifest(manifest, environment)
        return manifest
    }
}

extension DemoData {
    /// Sample meetings around `today` for screenshots and the example
    /// database's calendar: an unanswered invitation, a clash with planned
    /// work, a declined meeting and an all-day event.
    public static func calendarEvents(today: EpochDay, calendar: Calendar) -> [CalendarEvent] {
        func at(_ offset: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(day: today.adding(days: offset), minutesFromMidnight: hour * 60 + minute)
        }
        let work = ("work", "Work", "#0A84FF")
        let team = ("team", "Team", "#30B0C7")
        return [
            CalendarEvent(id: "demo-standup-0", calendarID: team.0, calendarTitle: team.1, calendarColorHex: team.2,
                          title: "Daily standup", start: at(0, 9, 30), end: at(0, 9, 45), participation: .accepted),
            CalendarEvent(id: "demo-incident-review", calendarID: work.0, calendarTitle: work.1, calendarColorHex: work.2,
                          title: "Incident review: checkout latency", start: at(0, 10, 30), end: at(0, 11, 30),
                          location: "Room 4B", organizer: "Dana", participation: .pending),
            CalendarEvent(id: "demo-vendor", calendarID: work.0, calendarTitle: work.1, calendarColorHex: work.2,
                          title: "Vendor sync", start: at(0, 15), end: at(0, 15, 30), participation: .declined),
            CalendarEvent(id: "demo-standup-1", calendarID: team.0, calendarTitle: team.1, calendarColorHex: team.2,
                          title: "Daily standup", start: at(1, 9, 30), end: at(1, 9, 45), participation: .accepted),
            CalendarEvent(id: "demo-architecture", calendarID: work.0, calendarTitle: work.1, calendarColorHex: work.2,
                          title: "Architecture review", start: at(1, 13), end: at(1, 14, 30),
                          organizer: "Sam", participation: .tentative),
            CalendarEvent(id: "demo-offsite", calendarID: team.0, calendarTitle: team.1, calendarColorHex: team.2,
                          title: "Team offsite", start: at(3, 0), end: at(4, 0), isAllDay: true, participation: .accepted),
            CalendarEvent(id: "demo-one-on-one", calendarID: work.0, calendarTitle: work.1, calendarColorHex: work.2,
                          title: "1:1 with manager", start: at(2, 16), end: at(2, 16, 30), participation: .accepted),
        ]
    }
}


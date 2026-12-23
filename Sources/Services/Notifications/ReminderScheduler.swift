import Foundation
import os
import Domain

/// Keeps the stored reminders and the operating system's pending
/// notifications in agreement with the current state of each task.
///
/// Reminders are persisted as well as handed to the system so that the app can
/// show "what will notify me today" without querying the notification daemon,
/// and so a restore from backup can rebuild them.
public struct ReminderScheduler: ReminderPlanning, OverdueNotifying {
    private let logger = Logger(subsystem: "com.kynora.app", category: "reminders")
    private let reminders: any ReminderRepository
    private let tasks: any TaskRepository
    private let sessions: any WorkSessionRepository
    private let plans: any DailyPlanRepository
    /// The user's calendar events on these days, declined ones included.
    private let events: @Sendable (ClosedRange<EpochDay>) async -> [CalendarEvent]
    private let delivery: any NotificationDelivering
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding

    public init(
        reminders: any ReminderRepository,
        tasks: any TaskRepository,
        sessions: any WorkSessionRepository,
        plans: any DailyPlanRepository,
        events: @escaping @Sendable (ClosedRange<EpochDay>) async -> [CalendarEvent] = { _ in [] },
        delivery: any NotificationDelivering,
        timeSource: any TimeSource,
        settings: any SettingsProviding
    ) {
        self.reminders = reminders
        self.tasks = tasks
        self.sessions = sessions
        self.plans = plans
        self.events = events
        self.delivery = delivery
        self.timeSource = timeSource
        self.settings = settings
    }

    private var policy: ReminderPolicy {
        ReminderPolicy(settings: settings.current, calendar: timeSource.calendar)
    }

    public func reschedule(for task: WorkTask) async {
        do {
            let now = timeSource.now
            let existing = try await reminders.reminders(taskID: task.id)
                .filter { $0.deliveredAt == nil }
            // The system already showed this one; remember that, so the
            // overdue check does not repeat it.
            for reminder in existing where reminder.kind == .overdue && reminder.fireAt <= now {
                try await reminders.markDelivered(id: reminder.id, at: reminder.fireAt)
            }
            await delivery.cancel(identifiers: existing.map(\.id.rawValue))
            try await reminders.deleteReminders(taskID: task.id)

            let progress = task.status == .inProgress
                ? WorkProgress(sessions: try await sessions.sessions(taskID: task.id)) : WorkProgress()
            var planned = policy.reminders(
                for: task,
                now: now,
                progress: progress,
                hours: try await workingHours(for: task.plannedDay),
                todayHours: try await workingHours(for: timeSource.today)
            )
            planned += existing.filter { $0.isSnooze && $0.fireAt > now && isRelevant($0, to: task) }
            for reminder in planned { try await reminders.save(reminder) }
            guard settings.current.notificationsEnabled else { return }
            await deliver(planned.map { request(for: $0, task: task) })
        } catch {
            logger.error("Could not reschedule reminders: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Whether a snoozed nudge still has a point: starting a task answers
    /// "time to start", stopping it answers "over estimate".
    private func isRelevant(_ snooze: Reminder, to task: WorkTask) -> Bool {
        guard task.status.isOpen, !task.isTrashed else { return false }
        return switch snooze.kind {
        case .taskStart, .missedStart:
            // Not once it moved to another day either.
            !task.status.hasStarted && task.plannedDay == timeSource.epochDay(snooze.fireAt)
        case .overEstimate, .leftRunning: task.status == .inProgress
        default: true
        }
    }

    private func workingHours(for day: EpochDay?) async throws -> WorkingHours? {
        guard let day else { return nil }
        return try await plans.plan(day: day)?.workingHours(settings: settings.current)
    }

    /// Shows this reminder again after the configured snooze time.
    public func snooze(_ kind: Reminder.Kind, taskID: TaskID?) async throws {
        let until = timeSource.now.addingTimeInterval(TimeInterval(max(1, settings.current.snoozeMinutes) * 60))
        try await reminders.save(.snooze(kind, taskID: taskID, until: until))
        if let taskID {
            guard let task = try await tasks.task(id: taskID) else { return }
            await reschedule(for: task)
        } else {
            await scheduleRoutines()
        }
    }

    public func planChanged(on day: EpochDay) async {
        await scheduleRoutines()
        do {
            var affected = try await tasks.tasks(matching: .planned(on: day)).filter(\.status.isOpen)
            // The end of the day matters to every running task.
            affected += try await tasks.tasks(matching: TaskQuery(statuses: [.inProgress])).filter { $0.plannedDay != day }
            for task in affected { await reschedule(for: task) }
        } catch {
            logger.error("Could not follow the plan change: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func cancel(taskID: TaskID) async {
        do {
            let existing = try await reminders.reminders(taskID: taskID).filter { $0.deliveredAt == nil }
            await delivery.cancel(identifiers: existing.map(\.id.rawValue))
            try await reminders.deleteReminders(taskID: taskID)
        } catch {
            logger.error("Could not cancel reminders: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Rebuilds every reminder: used at launch, after a settings change and
    /// after a restore, so the schedule can never drift from the data.
    public func rebuildAll() async {
        guard settings.current.notificationsEnabled else {
            await delivery.cancelAll()
            return
        }
        do {
            // Calendar changes being collected are not derived from tasks.
            await delivery.cancel(identifiers: delivery.pendingIdentifiers().filter { !Self.outlivesRebuild($0) })
            let open = try await tasks.tasks(matching: .open())
            for task in open { await reschedule(for: task) }
            await scheduleRoutines()
            await scheduleMeetings()
            logger.info("Rebuilt reminders for \(open.count) open task(s)")
        } catch {
            logger.error("Could not rebuild reminders: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static let routinePrefix = "routine-"

    /// The daily nudges: plan the day (repeating until it is confirmed) and
    /// review it. Replaces whatever was scheduled before.
    public func scheduleRoutines() async {
        let stale = await delivery.pendingIdentifiers().filter { $0.hasPrefix(Self.routinePrefix) }
        await delivery.cancel(identifiers: Array(stale))
        guard settings.current.notificationsEnabled else { return }
        do {
            let now = timeSource.now
            let today = timeSource.today
            let plans = try await plans.plans(in: today.value...today.adding(days: 6).value)
            let byDay = Dictionary(plans.map { ($0.day, $0) }, uniquingKeysWith: { first, _ in first })
            var routines = policy.routineReminders(from: now, days: 7, plans: byDay)
            if byDay[today]?.isConfirmed != true {
                routines += try await pendingPlanningSnoozes(after: now)
            }
            let todaySummary = await planningSummary(for: today)
            // Tied to the working hours already, so only a pause silences them.
            await deliver(respectsHours: false, routines.map { reminder in
                let isToday = timeSource.epochDay(reminder.fireAt) == today
                return routineRequest(reminder, body: isToday ? todaySummary : nil)
            })
        } catch {
            logger.error("Could not schedule the daily routine: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func pendingPlanningSnoozes(after now: Date) async throws -> [Reminder] {
        try await snoozes(after: now).filter { $0.taskID == nil && $0.kind == .morningPlanning }
    }

    /// Every snooze still running, for the bell.
    public func snoozes(after now: Date) async throws -> [Reminder] {
        try await reminders.pending(before: .distantFuture).filter { $0.isSnooze && $0.fireAt > now }
    }

    private func routineRequest(_ reminder: Reminder, body: String?, isImmediate: Bool = false) -> NotificationRequest {
        let isPlanning = reminder.kind == .morningPlanning
        return NotificationRequest(
            identifier: routineIdentifier(reminder),
            title: isPlanning ? "Plan your day" : "Review your day",
            body: isPlanning
                ? body ?? "Review yesterday's leftovers, today's deadlines and your recurring work."
                : "Record what you finished, what slipped and why.",
            fireAt: reminder.fireAt,
            isTimeSensitive: false,
            taskID: nil,
            category: isPlanning ? .planning : .review,
            kind: reminder.kind,
            isImmediate: isImmediate
        )
    }

    /// "2 carried over · 1 deadline · 3 meetings", or `nil` when all are zero.
    private func planningSummary(for day: EpochDay) async -> String? {
        let open = (try? await tasks.tasks(matching: .open())) ?? []
        let calendar = timeSource.calendar
        let carried = open.count { $0.isCarryOverCandidate(at: timeSource.now, calendar: calendar) }
        let due = open.count { task in task.dueAt.map { calendar.epochDay(for: $0) == day } ?? false }
        let meetings = await events(day...day).count(where: \.blocksTime)
        var parts: [String] = []
        if carried > 0 { parts.append("\(carried) carried over") }
        if due > 0 { parts.append(due == 1 ? "1 deadline" : "\(due) deadlines") }
        if meetings > 0 { parts.append(meetings == 1 ? "1 meeting" : "\(meetings) meetings") }
        return parts.isEmpty ? nil : "Today: " + parts.joined(separator: " · ")
    }

    // MARK: - Delivery

    /// Hands requests to macOS, leaving out those that fall in a pause or in
    /// quiet hours. A snooze was asked for, so quiet hours do not apply to it.
    private func deliver(respectsHours: Bool = true, _ requests: [NotificationRequest]) async {
        let current = settings.current
        guard current.pause != nil || (respectsHours && current.quietOutsideWorkingHours) else {
            await delivery.schedule(requests)
            return
        }
        var hoursByDay: [EpochDay: WorkingHours] = [:]
        var kept: [NotificationRequest] = []
        for request in requests {
            let day = timeSource.epochDay(request.fireAt)
            if hoursByDay[day] == nil {
                hoursByDay[day] = (try? await workingHours(for: day)) ?? WorkingHours(settings: current)
            }
            let isAskedFor = request.identifier.contains("snooze-") || request.kind == .leftRunning
            if !policy.isQuiet(
                at: request.fireAt, hours: hoursByDay[day] ?? WorkingHours(settings: current),
                respectsHours: respectsHours && !isAskedFor
            ) { kept.append(request) }
        }
        await delivery.schedule(kept)
    }

    // MARK: - Meetings

    private static let meetingPrefix = "meeting-"
    private static let meetingSnoozePrefix = "meetingsnooze-"
    private static let incomingID = "calendar-incoming"

    private static func outlivesRebuild(_ identifier: String) -> Bool {
        identifier == incomingID || identifier.hasPrefix(meetingSnoozePrefix) || identifier.hasPrefix(focusPrefix)
    }

    /// Reminders for the meetings of the next days, matching the calendar as
    /// it is now: a moved meeting moves its reminder, a cancelled one loses it.
    public func scheduleMeetings() async {
        let pending = await delivery.pendingIdentifiers()
        var stale = pending.filter { $0.hasPrefix(Self.meetingPrefix) }
        let current = settings.current
        guard current.notificationsEnabled, current.meetingRemindersEnabled else {
            await delivery.cancel(identifiers: Array(stale) + pending.filter { $0.hasPrefix(Self.meetingSnoozePrefix) })
            return
        }
        let now = timeSource.now
        let today = timeSource.today
        let meetings = await events(today...today.adding(days: 3)).filter { $0.blocksTime && $0.start > now }
        let known = Set(meetings.map { Self.meetingSnoozePrefix + $0.id })
        // A running meeting may still be snoozed; one that is gone may not.
        let running = Set(await events(today...today).filter { $0.end > now }.map { Self.meetingSnoozePrefix + $0.id })
        stale.formUnion(pending.filter { $0.hasPrefix(Self.meetingSnoozePrefix) && !known.contains($0) && !running.contains($0) })
        await delivery.cancel(identifiers: Array(stale))

        // A meeting added as a task already has that task's start reminder.
        let asTasks = current.taskStartRemindersEnabled
            ? Set(((try? await tasks.tasks(matching: TaskQuery(calendarEventIDs: Set(meetings.map(\.id))))) ?? [])
                .filter { $0.status.isOpen && $0.scheduledStartMinutes != nil }.compactMap(\.calendarEventID))
            : []
        await deliver(meetings.filter { !asTasks.contains($0.id) }.sorted { $0.start < $1.start }.prefix(20).compactMap { event in
            let fireAt = event.start.addingTimeInterval(TimeInterval(-max(0, current.meetingLeadMinutes) * 60))
            guard fireAt > now else { return nil }
            return meetingRequest(event, identifier: "\(Self.meetingPrefix)\(event.id)", fireAt: fireAt)
        })
    }

    public func snoozeMeeting(_ eventID: String) async {
        let today = timeSource.today
        guard let event = await events(today...today.adding(days: 3)).first(where: { $0.id == eventID }) else { return }
        let fireAt = timeSource.now.addingTimeInterval(TimeInterval(max(1, settings.current.snoozeMinutes) * 60))
        await delivery.schedule([meetingRequest(event, identifier: Self.meetingSnoozePrefix + eventID, fireAt: fireAt)])
    }

    private func meetingRequest(_ event: CalendarEvent, identifier: String, fireAt: Date) -> NotificationRequest {
        let minutes = Int((event.start.timeIntervalSince(fireAt) / 60).rounded())
        let title = minutes > 0 ? "\(event.title) in \(WorkloadPlanner.format(minutes))" : "Now: \(event.title)"
        return NotificationRequest(
            identifier: identifier,
            title: title,
            body: [timeText(event.start) + "–" + timeText(event.end), event.location].compactMap { $0 }.joined(separator: " · "),
            fireAt: fireAt,
            isTimeSensitive: true,
            taskID: nil,
            category: MeetingLink.find(in: event) == nil ? .meetingWithoutLink : .meeting,
            kind: .meeting,
            eventID: event.id
        )
    }

    /// One notification for calendar changes that came in close together; a
    /// later call replaces the text until it is shown.
    func announceIncoming(_ body: String, at fireAt: Date, isImmediate: Bool) async {
        guard settings.current.notificationsEnabled else { return }
        await deliver([NotificationRequest(
            identifier: Self.incomingID, title: "Calendar changes", body: body, fireAt: fireAt,
            isTimeSensitive: false, taskID: nil, category: .incoming, isImmediate: isImmediate
        )])
    }

    func cancelIncoming() async { await delivery.cancel(identifiers: [Self.incomingID]) }

    // MARK: - Focus

    private static let focusPrefix = "focus-"

    /// Break and back-to-work notifications for a focus session; `nil` ends it.
    public func scheduleFocus(_ session: FocusSession?) async {
        await delivery.cancel(identifiers: [Self.focusPrefix + "break", Self.focusPrefix + "back"])
        guard let session, settings.current.notificationsEnabled else { return }
        let now = timeSource.now
        func request(_ id: String, _ title: String, _ body: String, _ fireAt: Date) -> NotificationRequest {
            NotificationRequest(identifier: Self.focusPrefix + id, title: title, body: body, fireAt: fireAt, isTimeSensitive: true, taskID: session.taskID)
        }
        var requests: [NotificationRequest] = []
        if session.focusEnds > now {
            requests.append(request(
                "break", session.breakMinutes > 0 ? "Time for a break" : "Focus session done",
                "\(session.focusMinutes) minutes on “\(session.title)”." + (session.breakMinutes > 0 ? " Take \(session.breakMinutes) minutes." : ""),
                session.focusEnds
            ))
        }
        if session.breakMinutes > 0, session.breakEnds > now {
            requests.append(request("back", "Break is over", "Ready to go on with “\(session.title)”?", session.breakEnds))
        }
        // Asked for by starting the session, so a pause does not hold it back.
        await delivery.schedule(requests)
    }

    // MARK: - Catching up

    /// One notification for everything that came up while the Mac was off,
    /// plus the planning reminder when the day already started unplanned.
    public func notifyMissed(_ items: [AttentionItem], title: String = "while your Mac was off") async {
        guard settings.current.notificationsEnabled else { return }
        let now = timeSource.now
        var requests: [NotificationRequest] = []

        let missed = items.filter { $0.kind.section == .tasks }
        if !missed.isEmpty {
            // Counted here, so the overdue check does not list them again.
            for item in missed where item.kind == .overdue {
                guard let task = item.task else { continue }
                try? await reminders.save(Reminder(
                    id: Reminder.overdueID(task.id, on: timeSource.today),
                    taskID: task.id, fireAt: now, kind: .overdue, deliveredAt: now
                ))
            }
            let titles = missed.compactMap(\.task?.title)
            let shown = titles.prefix(2).joined(separator: ", ")
            requests.append(NotificationRequest(
                identifier: "digest-\(Int(now.timeIntervalSince1970))",
                title: missed.count == 1 ? "1 reminder \(title)" : "\(missed.count) reminders \(title)",
                body: titles.count > 2 ? "\(shown) and \(titles.count - 2) more" : shown,
                fireAt: now,
                isTimeSensitive: false,
                taskID: nil,
                category: .digest,
                isImmediate: true
            ))
        }
        if settings.current.morningPlanningReminderEnabled, items.contains(where: { $0.kind == .confirmPlan }) {
            requests.append(routineRequest(
                Reminder(fireAt: now, kind: .morningPlanning),
                body: await planningSummary(for: timeSource.today),
                isImmediate: true
            ))
        }
        await deliver(respectsHours: false, requests)
    }

    /// Shows what a reminder looks like, for Settings.
    public func sendTest() async {
        await delivery.schedule([NotificationRequest(
            identifier: "test-\(UUID().uuidString)",
            title: "Kynora reminders are working",
            body: "This is how your reminders will look.",
            fireAt: timeSource.now,
            isTimeSensitive: false,
            taskID: nil,
            isImmediate: true
        )])
    }

    /// Tells the user an automatic backup failed.
    public func notifyBackupFailed(_ message: String) async {
        await notifyFailure(id: "backup", title: "Backup failed", message: message)
    }

    /// Says that a screenshot was just taken. Not a reminder, so a pause or
    /// quiet hours do not hide it.
    func notifyScreenshot(taskTitle: String, isUnchanged: Bool, withSound: Bool) async {
        await delivery.schedule([NotificationRequest(
            identifier: "screenshot", title: "Screenshot taken",
            body: isUnchanged ? "\(taskTitle) · screen unchanged, nothing saved" : taskTitle,
            fireAt: timeSource.now, isTimeSensitive: false, taskID: nil, isImmediate: true, isSilent: !withSound
        )])
    }

    func notifyFailure(id: String, title: String, message: String) async {
        guard settings.current.notificationsEnabled else { return }
        await delivery.schedule([NotificationRequest(
            identifier: "\(id)-failed-\(timeSource.today.value)",
            title: title,
            body: message,
            fireAt: timeSource.now,
            isTimeSensitive: false,
            taskID: nil,
            isImmediate: true
        )])
    }

    /// Immediate nudges for work that has just gone overdue.
    ///
    /// Each (task, day) pair is recorded as a delivered `.overdue` `Reminder`
    /// before the notification is handed to the system, so a later check —
    /// even after the notification was shown and left the pending queue, or
    /// after a relaunch — never notifies about the same task twice in a day.
    public func notifyOverdue(_ tasks: [WorkTask]) async {
        let current = settings.current
        guard current.notificationsEnabled, current.overdueRemindersEnabled else { return }
        let now = timeSource.now
        let day = timeSource.today
        var requests: [NotificationRequest] = []
        for task in tasks where task.priority >= .medium {
            let id = Reminder.overdueID(task.id, on: day)
            do {
                let alreadyNotified = try await reminders.reminders(taskID: task.id)
                    .contains { $0.id == id && ($0.deliveredAt != nil || $0.fireAt <= now) }
                guard !alreadyNotified else { continue }
                try await reminders.save(
                    Reminder(id: id, taskID: task.id, fireAt: now, kind: .overdue, deliveredAt: now)
                )
            } catch {
                logger.error("Could not record overdue notification: \(error.localizedDescription, privacy: .public)")
                continue
            }
            requests.append(
                NotificationRequest(
                    identifier: id.rawValue,
                    title: "Overdue: \(task.title)",
                    body: overdueBody(for: task),
                    fireAt: now,
                    isTimeSensitive: task.priority >= .high,
                    taskID: task.id,
                    category: task.status.hasStarted ? .deadlineStarted : .deadlineNotStarted,
                    kind: .overdue,
                    isImmediate: true
                )
            )
        }
        await deliver(requests)
    }

    public func pendingReminders(taskID: TaskID) async -> [Reminder] {
        (try? await reminders.reminders(taskID: taskID))?.filter { $0.deliveredAt == nil } ?? []
    }

    // MARK: - Content

    private func request(for reminder: Reminder, task: WorkTask) -> NotificationRequest {
        let title: String
        let body: String
        let isStarted = task.status.hasStarted
        var category = NotificationCategory.plain
        switch reminder.kind {
        case .taskStart:
            title = task.priority == .critical ? "Starting now: \(task.title)" : "Time to start: \(task.title)"
            body = startBody(for: task)
            category = .taskStart
        case .missedStart:
            title = "Not started yet: \(task.title)"
            body = missedBody(for: task)
            category = .missedStart
        case .overEstimate:
            title = "Estimate used up: \(task.title)"
            body = task.estimatedMinutes.map { "Planned for \(WorkloadPlanner.format($0)). Finish, pause or keep going?" } ?? ""
            category = .overEstimate
        case .beforeDeadline:
            title = "Due soon: \(task.title)"
            body = deadlineBody(for: task)
            category = isStarted ? .deadlineStarted : .deadlineNotStarted
        case .overdue:
            title = "Overdue: \(task.title)"
            body = overdueBody(for: task)
            category = isStarted ? .deadlineStarted : .deadlineNotStarted
        case .leftRunning:
            title = "Still running: \(task.title)"
            body = "Your working day is over. Pause it, finish it or keep going?"
            category = .overEstimate
        case .custom, .morningPlanning, .dailyReview, .meeting:
            title = task.title
            body = task.details
        }
        return NotificationRequest(
            identifier: reminder.id.rawValue,
            title: title,
            body: body,
            fireAt: reminder.fireAt,
            isTimeSensitive: task.priority >= .high,
            taskID: task.id,
            category: category,
            kind: reminder.kind
        )
    }

    private func missedBody(for task: WorkTask) -> String {
        guard let start = task.scheduledStart(calendar: timeSource.calendar) else { return startBody(for: task) }
        return "Planned for \(timeText(start)) · \(startBody(for: task))"
    }

    private func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = timeSource.calendar
        formatter.timeZone = timeSource.calendar.timeZone
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: date)
    }

    private func startBody(for task: WorkTask) -> String {
        var parts = ["\(task.priority.title) priority"]
        if let estimate = task.estimatedMinutes {
            parts.append("about \(WorkloadPlanner.format(estimate))")
        }
        return parts.joined(separator: " · ")
    }

    private func deadlineBody(for task: WorkTask) -> String {
        guard let dueAt = task.dueAt else { return task.priority.title }
        return "Deadline at \(timeText(dueAt)) · \(task.priority.title) priority"
    }

    private func overdueBody(for task: WorkTask) -> String {
        task.priority.requiresExplicitResolution
            ? "This needs to be finished or rescheduled — it will not clear itself."
            : "Still open past its deadline."
    }

    private func routineIdentifier(_ reminder: Reminder) -> String {
        "\(Self.routinePrefix)\(reminder.kind.rawValue)-\(Int(reminder.fireAt.timeIntervalSince1970))"
    }
}

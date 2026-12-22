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
    private let logger = Logger(subsystem: "com.daylok.app", category: "reminders")
    private let reminders: any ReminderRepository
    private let tasks: any TaskRepository
    private let delivery: any NotificationDelivering
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding

    public init(
        reminders: any ReminderRepository,
        tasks: any TaskRepository,
        delivery: any NotificationDelivering,
        timeSource: any TimeSource,
        settings: any SettingsProviding
    ) {
        self.reminders = reminders
        self.tasks = tasks
        self.delivery = delivery
        self.timeSource = timeSource
        self.settings = settings
    }

    private var policy: ReminderPolicy {
        ReminderPolicy(settings: settings.current, calendar: timeSource.calendar)
    }

    public func reschedule(for task: WorkTask) async {
        do {
            let existing = try await reminders.reminders(taskID: task.id)
                .filter { $0.deliveredAt == nil }
            await delivery.cancel(identifiers: existing.map(\.id.rawValue))
            try await reminders.deleteReminders(taskID: task.id)

            let planned = policy.reminders(for: task, now: timeSource.now)
            for reminder in planned { try await reminders.save(reminder) }
            await delivery.schedule(planned.map { request(for: $0, task: task) })
        } catch {
            logger.error("Could not reschedule reminders: \(error.localizedDescription, privacy: .public)")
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
            await delivery.cancelAll()
            let open = try await tasks.tasks(matching: .open())
            for task in open { await reschedule(for: task) }
            await scheduleRoutines()
            logger.info("Rebuilt reminders for \(open.count) open task(s)")
        } catch {
            logger.error("Could not rebuild reminders: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The two fixed daily nudges: plan the morning, review the day.
    public func scheduleRoutines() async {
        let routines = policy.routineReminders(from: timeSource.now, days: 7)
        let requests = routines.map { reminder in
            NotificationRequest(
                identifier: routineIdentifier(reminder),
                title: reminder.kind == .morningPlanning ? "Plan your day" : "Review your day",
                body: reminder.kind == .morningPlanning
                    ? "Review yesterday's leftovers, today's deadlines and your recurring work."
                    : "Record what you finished, what slipped and why.",
                fireAt: reminder.fireAt,
                isTimeSensitive: false,
                taskID: nil
            )
        }
        await delivery.schedule(requests)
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
            let id = ReminderID(rawValue: "overdue-\(task.id.rawValue)-\(day.value)")
            do {
                let alreadyNotified = try await reminders.reminders(taskID: task.id)
                    .contains { $0.id == id && $0.deliveredAt != nil }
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
                    fireAt: now.addingTimeInterval(2),
                    isTimeSensitive: task.priority >= .high,
                    taskID: task.id
                )
            )
        }
        await delivery.schedule(requests)
    }

    public func pendingReminders(taskID: TaskID) async -> [Reminder] {
        (try? await reminders.reminders(taskID: taskID))?.filter { $0.deliveredAt == nil } ?? []
    }

    // MARK: - Content

    private func request(for reminder: Reminder, task: WorkTask) -> NotificationRequest {
        let title: String
        let body: String
        switch reminder.kind {
        case .taskStart:
            title = task.priority == .critical ? "Starting now: \(task.title)" : "Time to start: \(task.title)"
            body = startBody(for: task)
        case .beforeDeadline:
            title = "Due soon: \(task.title)"
            body = deadlineBody(for: task)
        case .overdue:
            title = "Overdue: \(task.title)"
            body = overdueBody(for: task)
        case .custom, .morningPlanning, .dailyReview:
            title = task.title
            body = task.details
        }
        return NotificationRequest(
            identifier: reminder.id.rawValue,
            title: title,
            body: body,
            fireAt: reminder.fireAt,
            isTimeSensitive: task.priority >= .high,
            taskID: task.id
        )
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
        let formatter = DateFormatter()
        formatter.calendar = timeSource.calendar
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return "Deadline at \(formatter.string(from: dueAt)) · \(task.priority.title) priority"
    }

    private func overdueBody(for task: WorkTask) -> String {
        task.priority.requiresExplicitResolution
            ? "This needs to be finished or rescheduled — it will not clear itself."
            : "Still open past its deadline."
    }

    private func routineIdentifier(_ reminder: Reminder) -> String {
        "routine-\(reminder.kind.rawValue)-\(timeSource.epochDay(reminder.fireAt).value)"
    }
}

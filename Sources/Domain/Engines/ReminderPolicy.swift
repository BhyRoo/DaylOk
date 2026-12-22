import Foundation

/// Decides which reminders a task earns. Priority changes *when* and *how
/// often* the user is nudged — never whether the task gets done.
public struct ReminderPolicy: Sendable {
    private let settings: AppSettings
    private let calendar: Calendar

    public init(settings: AppSettings, calendar: Calendar) {
        self.settings = settings
        self.calendar = calendar
    }

    /// Lead time before a deadline, scaled by priority.
    public func deadlineLead(for priority: Priority) -> TimeInterval {
        TimeInterval(settings.deadlineLeadMinutes * 60) * priority.deadlineLeadMultiplier
    }

    /// Lead time before a scheduled start, scaled by priority.
    public func startLead(for priority: Priority) -> TimeInterval {
        TimeInterval(priority.startLeadMinutes * 60)
    }

    public func reminders(for task: WorkTask, now: Date) -> [Reminder] {
        guard settings.notificationsEnabled, task.status.isOpen else { return [] }
        var reminders: [Reminder] = []

        if settings.taskStartRemindersEnabled,
           let start = task.scheduledStart(calendar: calendar) {
            let fireAt = start.addingTimeInterval(-startLead(for: task.priority))
            if fireAt > now {
                reminders.append(Reminder(taskID: task.id, fireAt: fireAt, kind: .taskStart))
            }
        }

        if settings.deadlineRemindersEnabled, let dueAt = task.dueAt {
            let fireAt = dueAt.addingTimeInterval(-deadlineLead(for: task.priority))
            if fireAt > now {
                reminders.append(Reminder(taskID: task.id, fireAt: fireAt, kind: .beforeDeadline))
            }
            if settings.overdueRemindersEnabled, task.priority.remindsWhenOverdue, dueAt > now {
                reminders.append(
                    Reminder(taskID: task.id, fireAt: dueAt.addingTimeInterval(60), kind: .overdue)
                )
            }
        }

        // Critical work planned for a day with no explicit time still gets one
        // nudge, at the start of the working day.
        if task.priority.remindsAtWorkdayStart,
           task.dueAt == nil,
           task.scheduledStartMinutes == nil,
           let plannedDay = task.plannedDay {
            let fireAt = calendar.date(day: plannedDay, minutesFromMidnight: settings.workdayStartMinutes)
            if fireAt > now {
                reminders.append(Reminder(taskID: task.id, fireAt: fireAt, kind: .taskStart))
            }
        }

        return reminders
    }

    /// The two fixed daily routine reminders, for the next `days` days.
    public func routineReminders(from now: Date, days: Int = 7) -> [Reminder] {
        guard settings.notificationsEnabled else { return [] }
        var reminders: [Reminder] = []
        let today = calendar.epochDay(for: now)

        for offset in 0..<days {
            let day = today.adding(days: offset)
            guard settings.isWorkingDay(day, calendar: calendar) else { continue }

            if settings.morningPlanningReminderEnabled {
                let fireAt = calendar.date(day: day, minutesFromMidnight: settings.morningPlanningMinutes)
                if fireAt > now {
                    reminders.append(Reminder(fireAt: fireAt, kind: .morningPlanning))
                }
            }
            if settings.dailyReviewReminderEnabled {
                let fireAt = calendar.date(day: day, minutesFromMidnight: settings.dailyReviewMinutes)
                if fireAt > now {
                    reminders.append(Reminder(fireAt: fireAt, kind: .dailyReview))
                }
            }
        }
        return reminders
    }
}

import Foundation

/// How much work a task has had so far, for the "over estimate" rule.
public struct WorkProgress: Hashable, Sendable {
    /// Seconds in finished sessions.
    public var closedSeconds: Int
    /// When the open session began, if the task is running.
    public var runningSince: Date?

    public init(closedSeconds: Int = 0, runningSince: Date? = nil) {
        self.closedSeconds = closedSeconds
        self.runningSince = runningSince
    }

    public init(sessions: [WorkSession]) {
        closedSeconds = sessions.reduce(0) { total, session in
            total + (session.endedAt.map { session.seconds(now: $0) } ?? 0)
        }
        runningSince = sessions.last(where: \.isRunning)?.startedAt
    }
}

/// Decides which reminders a task earns. Priority changes *when* and *how
/// often* the user is nudged — never whether the task gets done.
///
/// The bell (`AttentionBuilder`) uses the same moments, so a banner and its
/// entry in the list can never disagree.
public struct ReminderPolicy: Sendable {
    /// Missed-start nudges are only scheduled this far ahead; the daily
    /// rebuild adds later ones. Keeps the number of pending notifications low.
    private static let missedStartHorizon: TimeInterval = 48 * 3600

    private let settings: AppSettings
    private let calendar: Calendar

    public init(settings: AppSettings, calendar: Calendar) {
        self.settings = settings
        self.calendar = calendar
    }

    // MARK: - Moments

    /// Lead time before a deadline, scaled by priority.
    public func deadlineLead(for priority: Priority) -> TimeInterval {
        TimeInterval(settings.deadlineLeadMinutes * 60) * priority.deadlineLeadMultiplier
    }

    /// Lead time before a scheduled start, by priority.
    public func startLead(for priority: Priority) -> TimeInterval {
        TimeInterval(settings.startLeadMinutes(for: priority) * 60)
    }

    /// When a scheduled start counts as missed.
    public func missedStart(after start: Date) -> Date {
        start.addingTimeInterval(TimeInterval(settings.missedStartDelayMinutes * 60))
    }

    /// When the running task will have used up its estimate (plus the
    /// configured delay), or `nil` when it is not running or has no estimate.
    public func overEstimateAt(_ task: WorkTask, progress: WorkProgress) -> Date? {
        guard task.status == .inProgress,
              let estimate = task.estimatedMinutes, estimate > 0,
              let runningSince = progress.runningSince
        else { return nil }
        let remaining = estimate * 60 - progress.closedSeconds + settings.overEstimateDelayMinutes * 60
        return runningSince.addingTimeInterval(TimeInterval(remaining))
    }

    /// When a running timer counts as forgotten: the end of the working day,
    /// overtime included. `nil` on days off.
    public func leftRunningAt(on day: EpochDay, hours: WorkingHours) -> Date? {
        guard settings.isWorkingDay(day, calendar: calendar) else { return nil }
        return calendar.date(day: day, minutesFromMidnight: hours.latestEndMinutes)
            .addingTimeInterval(TimeInterval(settings.leftRunningDelayMinutes * 60))
    }

    /// Whether a reminder at `date` should stay silent: during a pause, or —
    /// when the user asked for it — outside that day's working hours.
    public func isQuiet(at date: Date, hours: WorkingHours, respectsHours: Bool = true) -> Bool {
        if let pause = settings.pause, date >= pause.from, date < pause.until { return true }
        guard respectsHours, settings.quietOutsideWorkingHours else { return false }
        let day = calendar.epochDay(for: date)
        guard settings.isWorkingDay(day, calendar: calendar) else { return true }
        return date < calendar.date(day: day, minutesFromMidnight: hours.startMinutes)
            || date > calendar.date(day: day, minutesFromMidnight: hours.latestEndMinutes)
    }

    /// When the day's first planning reminder is due, or `nil` on days off.
    public func planningTime(on day: EpochDay, hours: WorkingHours) -> Date? {
        guard settings.isWorkingDay(day, calendar: calendar) else { return nil }
        return calendar.date(
            day: day,
            minutesFromMidnight: max(0, hours.startMinutes - settings.planningLeadMinutes)
        )
    }

    // MARK: - Reminders

    /// `hours` are the working hours of the task's day (settings if omitted).
    public func reminders(
        for task: WorkTask,
        now: Date,
        progress: WorkProgress = WorkProgress(),
        hours: WorkingHours? = nil,
        todayHours: WorkingHours? = nil
    ) -> [Reminder] {
        guard settings.notificationsEnabled, task.status.isOpen else { return [] }
        var reminders: [Reminder] = []
        func add(_ kind: Reminder.Kind, at fireAt: Date) {
            if fireAt > now { reminders.append(Reminder(taskID: task.id, fireAt: fireAt, kind: kind)) }
        }

        // Start and missed start only make sense before work has begun.
        if !task.status.hasStarted, let start = task.scheduledStart(calendar: calendar) {
            if settings.taskStartRemindersEnabled {
                add(.taskStart, at: start.addingTimeInterval(-startLead(for: task.priority)))
            }
            if settings.missedStartRemindersEnabled, start.timeIntervalSince(now) < Self.missedStartHorizon {
                let missed = missedStart(after: start)
                add(.missedStart, at: missed)
                if settings.missedStartRepeatMinutes > 0 {
                    add(.missedStart, at: missed.addingTimeInterval(TimeInterval(settings.missedStartRepeatMinutes * 60)))
                }
            }
        }

        if settings.overEstimateRemindersEnabled, let fireAt = overEstimateAt(task, progress: progress) {
            add(.overEstimate, at: fireAt)
        }

        if settings.leftRunningRemindersEnabled, task.status == .inProgress,
           let fireAt = leftRunningAt(on: calendar.epochDay(for: now), hours: todayHours ?? WorkingHours(settings: settings)) {
            add(.leftRunning, at: fireAt)
        }

        if settings.deadlineRemindersEnabled, let dueAt = task.dueAt {
            add(.beforeDeadline, at: dueAt.addingTimeInterval(-deadlineLead(for: task.priority)))
            if settings.overdueRemindersEnabled, task.priority.remindsWhenOverdue, dueAt > now {
                let fireAt = dueAt.addingTimeInterval(60)
                // The id `OverdueMonitor` uses, so the two never both notify.
                reminders.append(Reminder(
                    id: Reminder.overdueID(task.id, on: calendar.epochDay(for: fireAt)),
                    taskID: task.id,
                    fireAt: fireAt,
                    kind: .overdue
                ))
            }
        }

        // Critical work planned for a day with no explicit time still gets one
        // nudge, at the start of the working day.
        if task.priority.remindsAtWorkdayStart,
           settings.taskStartRemindersEnabled,
           !task.status.hasStarted,
           task.dueAt == nil,
           task.scheduledStartMinutes == nil,
           let plannedDay = task.plannedDay {
            let start = hours?.startMinutes ?? settings.workdayStartMinutes
            add(.taskStart, at: calendar.date(day: plannedDay, minutesFromMidnight: start))
        }

        return reminders
    }

    /// The daily routine for the next `days` days: planning at the start of
    /// the working day — repeated until the plan is confirmed — and the review.
    ///
    /// `plans` supplies days with their own hours and days already confirmed.
    public func routineReminders(
        from now: Date,
        days: Int = 7,
        plans: [EpochDay: DailyPlan] = [:]
    ) -> [Reminder] {
        guard settings.notificationsEnabled else { return [] }
        var reminders: [Reminder] = []
        let today = calendar.epochDay(for: now)

        for offset in 0..<days {
            let day = today.adding(days: offset)
            guard settings.isWorkingDay(day, calendar: calendar) else { continue }
            let plan = plans[day]
            let hours = plan?.workingHours(settings: settings) ?? WorkingHours(settings: settings)

            if settings.morningPlanningReminderEnabled, plan?.isConfirmed != true,
               let first = planningTime(on: day, hours: hours) {
                let repeats = settings.planningRepeatMinutes > 0 ? max(0, settings.planningMaxRepeats) : 0
                for index in 0...repeats {
                    let fireAt = first.addingTimeInterval(TimeInterval(index * settings.planningRepeatMinutes * 60))
                    if fireAt > now { reminders.append(Reminder(fireAt: fireAt, kind: .morningPlanning)) }
                }
            }
            if settings.dailyReviewReminderEnabled, plan?.reviewedAt == nil {
                let fireAt = calendar.date(day: day, minutesFromMidnight: max(0, hours.endMinutes - settings.reviewLeadMinutes))
                if fireAt > now {
                    reminders.append(Reminder(fireAt: fireAt, kind: .dailyReview))
                }
            }
        }
        return reminders
    }
}

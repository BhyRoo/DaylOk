import Foundation

/// One entry in the bell: something that needs the user now.
public struct AttentionItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case overdue
        case overEstimate
        /// Still running after the working day ended.
        case leftRunning
        case missedStart
        case deadlineSoon
        case startDue
        /// Today's plan has not been confirmed.
        case confirmPlan
        /// Planned for today without a time.
        case needsTime
        /// In the Backlog, with a deadline today.
        case backlogDueToday

        public var section: Section {
            switch self {
            case .overdue, .overEstimate, .leftRunning, .missedStart, .deadlineSoon, .startDue: .tasks
            case .confirmPlan, .needsTime, .backlogDueToday: .planToday
            }
        }

        /// The notification this entry corresponds to; `nil` = none.
        public var reminderKind: Reminder.Kind? {
            switch self {
            case .overdue: .overdue
            case .overEstimate: .overEstimate
            case .leftRunning: .leftRunning
            case .missedStart: .missedStart
            case .deadlineSoon: .beforeDeadline
            case .startDue: .taskStart
            case .confirmPlan: .morningPlanning
            case .needsTime, .backlogDueToday: nil
            }
        }
    }

    public enum Section: Hashable, Sendable, CaseIterable {
        case tasks
        case planToday
    }

    public var kind: Kind
    public var task: WorkTask?
    /// When this started needing attention.
    public var since: Date
    public var day: EpochDay

    public init(kind: Kind, task: WorkTask? = nil, since: Date, day: EpochDay) {
        self.kind = kind
        self.task = task
        self.since = since
        self.day = day
    }

    /// Stable while the reason stays the same, so "seen" is remembered; a new
    /// reason, a new time or a new day counts as new.
    public var id: String {
        "\(kind.rawValue)-\(task?.id.rawValue ?? "day")-\(day.value)-\(Int(since.timeIntervalSince1970))"
    }
}

/// Derives the bell's contents. Nothing is stored: an entry disappears by
/// itself once the task is started, planned, finished or moved.
public struct AttentionBuilder: Sendable {
    private let settings: AppSettings
    private let calendar: Calendar

    public init(settings: AppSettings, calendar: Calendar) {
        self.settings = settings
        self.calendar = calendar
    }

    public func items(
        openTasks: [WorkTask],
        plan: DailyPlan?,
        progress: [TaskID: WorkProgress] = [:],
        snoozed: [Reminder] = [],
        now: Date
    ) -> [AttentionItem] {
        let today = calendar.epochDay(for: now)
        let policy = ReminderPolicy(settings: settings, calendar: calendar)
        let quietTasks = Set(snoozed.filter { $0.fireAt > now }.compactMap(\.taskID))
        let isPlanningSnoozed = snoozed.contains {
            $0.taskID == nil && $0.kind == .morningPlanning && $0.fireAt > now
        }

        let hours = plan?.workingHours(settings: settings) ?? WorkingHours(settings: settings)
        var tasks: [AttentionItem] = []
        var toPlan: [AttentionItem] = []
        for task in openTasks {
            // One entry per task: the most pressing reason wins.
            if let (kind, since) = reason(for: task, today: today, progress: progress[task.id], hours: hours, policy: policy, now: now) {
                if !quietTasks.contains(task.id) {
                    tasks.append(AttentionItem(kind: kind, task: task, since: since, day: today))
                }
            } else if task.plannedDay == today, task.scheduledStartMinutes == nil, !task.status.hasStarted {
                toPlan.append(AttentionItem(kind: .needsTime, task: task, since: calendar.date(from: today), day: today))
            } else if task.plannedDay == nil, !task.status.hasStarted,
                      let dueAt = task.dueAt, calendar.epochDay(for: dueAt) == today {
                toPlan.append(AttentionItem(kind: .backlogDueToday, task: task, since: calendar.date(from: today), day: today))
            }
        }

        if plan?.isConfirmed != true, !isPlanningSnoozed,
           let planningTime = policy.planningTime(on: today, hours: hours), planningTime <= now {
            toPlan.insert(AttentionItem(kind: .confirmPlan, since: planningTime, day: today), at: 0)
        }
        return tasks.sorted { lhs, rhs in
            let left = lhs.task?.priority ?? .low, right = rhs.task?.priority ?? .low
            return left == right ? lhs.since < rhs.since : left > right
        } + toPlan
    }

    private func reason(
        for task: WorkTask,
        today: EpochDay,
        progress: WorkProgress?,
        hours: WorkingHours,
        policy: ReminderPolicy,
        now: Date
    ) -> (AttentionItem.Kind, Date)? {
        if settings.overdueRemindersEnabled, task.priority.remindsWhenOverdue, let dueAt = task.dueAt, dueAt < now {
            return (.overdue, dueAt)
        }
        if settings.leftRunningRemindersEnabled, task.status == .inProgress,
           let end = policy.leftRunningAt(on: today, hours: hours), end <= now,
           // Started after hours on purpose: not forgotten.
           (progress?.runningSince ?? .distantPast) < end {
            return (.leftRunning, end)
        }
        if settings.overEstimateRemindersEnabled, let progress,
           let crossed = policy.overEstimateAt(task, progress: progress), crossed <= now {
            return (.overEstimate, crossed)
        }
        let start = task.plannedDay == today && !task.status.hasStarted
            ? task.scheduledStart(calendar: calendar) : nil
        if settings.missedStartRemindersEnabled, let start {
            let missed = policy.missedStart(after: start)
            if missed <= now { return (.missedStart, missed) }
        }
        if settings.deadlineRemindersEnabled, let dueAt = task.dueAt, dueAt >= now {
            let warned = dueAt.addingTimeInterval(-policy.deadlineLead(for: task.priority))
            if warned <= now { return (.deadlineSoon, warned) }
        }
        if settings.taskStartRemindersEnabled, let start {
            let due = start.addingTimeInterval(-policy.startLead(for: task.priority))
            if due <= now { return (.startDue, due) }
        }
        return nil
    }
}

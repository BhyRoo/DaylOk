import Foundation

public struct PlanWarning: Hashable, Identifiable, Sendable {
    public enum Severity: Int, Sendable, Comparable {
        case info = 0, caution = 1, critical = 2
        public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public enum Kind: String, Sendable {
        case overloaded
        case tooManyCritical
        case tooManyHighPriority
        case scheduleConflict
        case deadlineAtRisk
        case unresolvedCarryOver
    }

    public var id: String { "\(kind.rawValue)-\(message)" }
    public let kind: Kind
    public let severity: Severity
    public let message: String
    public let taskIDs: [TaskID]

    public init(kind: Kind, severity: Severity, message: String, taskIDs: [TaskID] = []) {
        self.kind = kind
        self.severity = severity
        self.message = message
        self.taskIDs = taskIDs
    }
}

public struct Workload: Hashable, Sendable {
    public let day: EpochDay
    public let capacityMinutes: Int
    public let plannedMinutes: Int
    public let completedMinutes: Int
    public let actualMinutes: Int
    public let taskCount: Int
    public let completedCount: Int

    public init(
        day: EpochDay,
        capacityMinutes: Int,
        plannedMinutes: Int,
        completedMinutes: Int,
        actualMinutes: Int,
        taskCount: Int,
        completedCount: Int
    ) {
        self.day = day
        self.capacityMinutes = capacityMinutes
        self.plannedMinutes = plannedMinutes
        self.completedMinutes = completedMinutes
        self.actualMinutes = actualMinutes
        self.taskCount = taskCount
        self.completedCount = completedCount
    }

    public var remainingMinutes: Int { max(0, capacityMinutes - plannedMinutes) }
    public var overloadMinutes: Int { max(0, plannedMinutes - capacityMinutes) }
    public var isOverloaded: Bool { plannedMinutes > capacityMinutes }
    public var utilisation: Double {
        capacityMinutes > 0 ? Double(plannedMinutes) / Double(capacityMinutes) : 0
    }
}

/// How much of today's working hours are actually left, and whether what is
/// still open on the plan will realistically fit before the day ends.
///
/// `Workload` measures planned minutes against the *whole* day's capacity —
/// useful once, in the morning. This measures against what is left *right
/// now*, which is the number that matters once the day is already under way:
/// at 16:20 in an 8–5 day, capacity is still "8h", but only 40 minutes are
/// actually left to work with.
public struct RemainingCapacity: Hashable, Sendable {
    public let now: Date
    public let remainingMinutes: Int
    public let hasWorkdayStarted: Bool
    public let hasWorkdayEnded: Bool
    /// Total estimate of every still-open task planned for today, in the
    /// order the user is working through them.
    public let remainingPlannedMinutes: Int
    /// Open tasks whose estimates fit inside `remainingMinutes`, taken in
    /// order — a greedy "what can still realistically get done today".
    public let fittingTaskIDs: [TaskID]
    /// The rest: open tasks that, at the current pace, probably will not get
    /// finished before the day ends.
    public let atRiskTaskIDs: [TaskID]

    public init(
        now: Date,
        remainingMinutes: Int,
        hasWorkdayStarted: Bool,
        hasWorkdayEnded: Bool,
        remainingPlannedMinutes: Int,
        fittingTaskIDs: [TaskID],
        atRiskTaskIDs: [TaskID]
    ) {
        self.now = now
        self.remainingMinutes = remainingMinutes
        self.hasWorkdayStarted = hasWorkdayStarted
        self.hasWorkdayEnded = hasWorkdayEnded
        self.remainingPlannedMinutes = remainingPlannedMinutes
        self.fittingTaskIDs = fittingTaskIDs
        self.atRiskTaskIDs = atRiskTaskIDs
    }

    public var isOverCapacity: Bool { remainingPlannedMinutes > remainingMinutes }
    public var overflowMinutes: Int { max(0, remainingPlannedMinutes - remainingMinutes) }
}

/// Computes the load of a planned day and the warnings the user must see
/// before committing to it.
public struct WorkloadPlanner: Sendable {
    private let settings: AppSettings
    private let calendar: Calendar

    public init(settings: AppSettings, calendar: Calendar) {
        self.settings = settings
        self.calendar = calendar
    }

    public func workload(
        day: EpochDay,
        tasks: [WorkTask],
        sessions: [WorkSession],
        capacityOverride: Int? = nil,
        now: Date
    ) -> Workload {
        let capacity = capacityOverride ?? settings.dailyCapacityMinutes
        let planned = tasks
            .filter { $0.status != .cancelled }
            .reduce(0) { $0 + $1.plannedMinutes(default: settings.defaultEstimateMinutes) }
        let completed = tasks
            .filter { $0.status == .completed }
            .reduce(0) { $0 + $1.plannedMinutes(default: settings.defaultEstimateMinutes) }
        let actual = sessions.reduce(0) { total, session in
            total + (session.minutesPerDay(now: now, calendar: calendar)[day] ?? 0)
        }
        return Workload(
            day: day,
            capacityMinutes: capacity,
            plannedMinutes: planned,
            completedMinutes: completed,
            actualMinutes: actual,
            taskCount: tasks.count,
            completedCount: tasks.count(where: { $0.status == .completed })
        )
    }

    /// Only meaningful for *today*: how much working time is actually left
    /// right now, and whether the open tasks still on the plan will fit in
    /// it. `openTasksInPlanOrder` should already be in the order the user
    /// intends to work through them (closed tasks are ignored either way).
    ///
    /// `hours` is today's own working day (shifted start, overtime) when the
    /// plan sets one; otherwise the settings' hours apply.
    public func remainingCapacity(
        openTasksInPlanOrder: [WorkTask],
        now: Date,
        hours: WorkingHours? = nil
    ) -> RemainingCapacity {
        let today = calendar.epochDay(for: now)
        let hours = hours ?? WorkingHours(settings: settings)
        let dayStart = calendar.date(day: today, minutesFromMidnight: hours.startMinutes)
        let dayEnd = calendar.date(day: today, minutesFromMidnight: hours.latestEndMinutes)
        let hasStarted = now >= dayStart
        let hasEnded = now >= dayEnd

        let remaining: Int = if hasEnded {
            0
        } else if !hasStarted {
            max(0, Int(dayEnd.timeIntervalSince(dayStart) / 60))
        } else {
            max(0, Int(dayEnd.timeIntervalSince(now) / 60))
        }

        let open = openTasksInPlanOrder.filter(\.status.isOpen)
        var runningTotal = 0
        var fitting: [TaskID] = []
        var atRisk: [TaskID] = []
        for task in open {
            let minutes = task.plannedMinutes(default: settings.defaultEstimateMinutes)
            if runningTotal + minutes <= remaining {
                runningTotal += minutes
                fitting.append(task.id)
            } else {
                atRisk.append(task.id)
            }
        }

        return RemainingCapacity(
            now: now,
            remainingMinutes: remaining,
            hasWorkdayStarted: hasStarted,
            hasWorkdayEnded: hasEnded,
            remainingPlannedMinutes: open.reduce(0) { $0 + $1.plannedMinutes(default: settings.defaultEstimateMinutes) },
            fittingTaskIDs: fitting,
            atRiskTaskIDs: atRisk
        )
    }

    public func warnings(
        day: EpochDay,
        tasks: [WorkTask],
        workload: Workload,
        now: Date
    ) -> [PlanWarning] {
        var warnings: [PlanWarning] = []

        if workload.isOverloaded {
            warnings.append(
                PlanWarning(
                    kind: .overloaded,
                    severity: workload.overloadMinutes > 120 ? .critical : .caution,
                    message: "Planned work exceeds the day by \(Self.format(workload.overloadMinutes)). "
                        + "Capacity is \(Self.format(workload.capacityMinutes)).",
                    taskIDs: tasks.filter { $0.priority.isFlexible }.map(\.id)
                )
            )
        }

        let criticals = tasks.filter { $0.priority == .critical && $0.status.isOpen }
        if criticals.count > settings.maxCriticalTasksPerDay {
            warnings.append(
                PlanWarning(
                    kind: .tooManyCritical,
                    severity: .critical,
                    message: "\(criticals.count) critical tasks planned — the limit you set is \(settings.maxCriticalTasksPerDay).",
                    taskIDs: criticals.map(\.id)
                )
            )
        }

        let highs = tasks.filter { $0.priority == .high && $0.status.isOpen }
        if highs.count > settings.maxHighPriorityTasksPerDay {
            warnings.append(
                PlanWarning(
                    kind: .tooManyHighPriority,
                    severity: .caution,
                    message: "\(highs.count) high-priority tasks planned — the limit you set is \(settings.maxHighPriorityTasksPerDay).",
                    taskIDs: highs.map(\.id)
                )
            )
        }

        warnings.append(contentsOf: conflicts(tasks: tasks))
        warnings.append(contentsOf: deadlineRisks(tasks: tasks, workload: workload, now: now))

        let carryOvers = tasks.filter { $0.carriedOverCount > 2 && $0.status.isOpen }
        if !carryOvers.isEmpty {
            warnings.append(
                PlanWarning(
                    kind: .unresolvedCarryOver,
                    severity: .caution,
                    message: "\(carryOvers.count) task(s) have been carried over more than twice — consider rescoping or dropping them.",
                    taskIDs: carryOvers.map(\.id)
                )
            )
        }

        return warnings.sorted { $0.severity > $1.severity }
    }

    /// Overlapping wall-clock slots among tasks that have an explicit start time.
    ///
    /// Every overlapping *pair* is reported, not just neighbours in start
    /// order: a long block (09:00–12:00) conflicts with everything that starts
    /// inside it, even when a shorter task sits between them.
    private func conflicts(tasks: [WorkTask]) -> [PlanWarning] {
        let timed = tasks
            .filter { $0.status.isOpen && $0.scheduledStartMinutes != nil }
            .map { task -> (task: WorkTask, start: Int, end: Int) in
                let start = task.scheduledStartMinutes ?? 0
                return (task, start, start + task.plannedMinutes(default: settings.defaultEstimateMinutes))
            }
            .sorted { $0.start < $1.start }
        guard timed.count > 1 else { return [] }

        var warnings: [PlanWarning] = []
        for index in 1..<timed.count {
            let current = timed[index]
            // Sorted by start, so an earlier slot overlaps iff it ends after `current` starts.
            for earlier in timed[..<index] where current.start < earlier.end {
                let overlap = min(earlier.end, current.end) - current.start
                warnings.append(
                    PlanWarning(
                        kind: .scheduleConflict,
                        severity: .caution,
                        message: "“\(earlier.task.title)” and “\(current.task.title)” overlap by \(Self.format(overlap)).",
                        taskIDs: [earlier.task.id, current.task.id]
                    )
                )
            }
        }
        return warnings
    }

    /// A deadline is at risk when the remaining work due by then — this task
    /// plus every open task due no later than it — does not fit in the time
    /// left before it. Estimates accumulate: two 2-hour tasks due in three
    /// hours are both at risk, even though each fits on its own.
    private func deadlineRisks(tasks: [WorkTask], workload: Workload, now: Date) -> [PlanWarning] {
        let pending = tasks
            .compactMap { task -> (task: WorkTask, dueAt: Date)? in
                guard task.status.isOpen, let dueAt = task.dueAt, dueAt > now else { return nil }
                return (task, dueAt)
            }
            .sorted { $0.dueAt < $1.dueAt }

        var atRisk: [WorkTask] = []
        var minutesDueSoFar = 0
        var index = 0
        while index < pending.count {
            // Tasks sharing a deadline compete for the same time, so add them together.
            let dueAt = pending[index].dueAt
            let group = pending[index...].prefix { $0.dueAt == dueAt }
            minutesDueSoFar += group.reduce(0) { $0 + $1.task.plannedMinutes(default: settings.defaultEstimateMinutes) }
            let minutesLeft = Int(dueAt.timeIntervalSince(now) / 60)
            if minutesDueSoFar > minutesLeft { atRisk.append(contentsOf: group.map(\.task)) }
            index += group.count
        }
        guard !atRisk.isEmpty else { return [] }
        return [
            PlanWarning(
                kind: .deadlineAtRisk,
                severity: atRisk.contains(where: { $0.priority >= .high }) ? .critical : .caution,
                message: "\(atRisk.count) task(s) need more time than is left before their deadline.",
                taskIDs: atRisk.map(\.id)
            ),
        ]
    }

    public static func format(_ minutes: Int) -> String {
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return "\(remainder)m" }
        if remainder == 0 { return "\(hours)h" }
        return "\(hours)h \(remainder)m"
    }
}

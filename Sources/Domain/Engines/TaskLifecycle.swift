import Foundation

/// The result of a lifecycle operation: the new task state, the events to
/// append, and whether the running work session should start or stop.
///
/// Returning a description of the change (rather than mutating storage here)
/// keeps the rules pure and lets the service layer persist them atomically.
public struct TaskMutation: Sendable {
    public var task: WorkTask
    public var events: [TaskEvent]
    public var startsSession: Bool
    public var stopsSession: Bool

    public init(task: WorkTask, events: [TaskEvent], startsSession: Bool = false, stopsSession: Bool = false) {
        self.task = task
        self.events = events
        self.startsSession = startsSession
        self.stopsSession = stopsSession
    }
}

/// Enforces the task state machine. Every status change in the application
/// goes through here, so illegal transitions are impossible and the activity
/// timeline can never drift from the task's actual history.
public struct TaskLifecycle: Sendable {
    private let calendar: Calendar

    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    public func transition(
        _ task: WorkTask,
        to status: TaskStatus,
        at now: Date,
        detail: String? = nil
    ) throws -> TaskMutation {
        guard task.status != status else {
            return TaskMutation(task: task, events: [])
        }
        if status == .completed, !task.status.hasStarted, task.status.isOpen {
            throw DomainError.conflict("Start “\(task.title)” before completing it.")
        }
        guard task.status.allowedTransitions.contains(status) else {
            throw DomainError.conflict("Cannot move a \(task.status.title) task to \(status.title).")
        }

        var updated = task
        let previous = task.status
        updated.status = status
        updated.updatedAt = now

        switch status {
        case .completed:
            updated.completedAt = now
            updated.completionPercent = 100
            if updated.plannedDay == nil { updated.plannedDay = calendar.epochDay(for: now) }
        case .cancelled:
            updated.cancelledAt = now
        case .backlog:
            // The Backlog is "not on any day": a lingering day or start time
            // would keep the task in a plan the user can no longer see it in.
            updated.completedAt = nil
            updated.cancelledAt = nil
            updated.plannedDay = nil
            updated.scheduledStartMinutes = nil
        case .planned, .inProgress, .paused:
            // Every state that is "on the plan" has a day; default to today.
            updated.completedAt = nil
            updated.cancelledAt = nil
            if updated.plannedDay == nil { updated.plannedDay = calendar.epochDay(for: now) }
        }
        // Reopened work starts again from zero rather than showing 100%.
        if previous == .completed { updated.completionPercent = 0 }

        var events = [
            TaskEvent(
                taskID: task.id,
                kind: .statusChanged,
                at: now,
                fromStatus: previous,
                toStatus: status,
                detail: detail
            ),
        ]
        if previous == .inProgress {
            events.append(TaskEvent(taskID: task.id, kind: .sessionStopped, at: now))
        }
        if status == .inProgress {
            events.append(TaskEvent(taskID: task.id, kind: .sessionStarted, at: now))
        }

        return TaskMutation(
            task: updated,
            events: events,
            startsSession: status == .inProgress,
            stopsSession: previous == .inProgress
        )
    }

    public func start(_ task: WorkTask, at now: Date) throws -> TaskMutation {
        try transition(task, to: .inProgress, at: now)
    }

    public func pause(_ task: WorkTask, at now: Date, note: String? = nil) throws -> TaskMutation {
        try transition(task, to: .paused, at: now, detail: note)
    }

    public func complete(_ task: WorkTask, at now: Date, note: String? = nil) throws -> TaskMutation {
        try transition(task, to: .completed, at: now, detail: note)
    }

    public func cancel(_ task: WorkTask, at now: Date, reason: String?) throws -> TaskMutation {
        try transition(task, to: .cancelled, at: now, detail: reason)
    }

    /// Moves a task to another day. History is preserved: the previous plan is
    /// recorded as an event, never overwritten silently.
    ///
    /// Only open work can be moved — completed or cancelled tasks must be
    /// reopened first. An Backlog task becomes `.planned` through `transition`,
    /// so the status change is validated and recorded like any other.
    public func reschedule(
        _ task: WorkTask,
        to day: EpochDay,
        at now: Date,
        reason: String? = nil,
        isCarryOver: Bool = false
    ) throws -> TaskMutation {
        guard task.status.isOpen else {
            throw DomainError.conflict("Cannot reschedule a \(task.status.title) task — reopen it first.")
        }
        var updated = task
        let previousDay = task.plannedDay
        updated.plannedDay = day
        updated.updatedAt = now
        if isCarryOver {
            updated.carriedOverCount += 1
            if let reason, !reason.isEmpty { updated.delayReason = reason }
        }

        var events: [TaskEvent] = []
        if updated.status == .backlog {
            let planned = try transition(updated, to: .planned, at: now)
            updated = planned.task
            events = planned.events
        }

        let from = previousDay.map { String(describing: calendar.date(from: $0)) } ?? "unplanned"
        events.append(
            TaskEvent(
                taskID: task.id,
                kind: isCarryOver ? .carriedOver : .rescheduled,
                at: now,
                detail: reason ?? "Moved from \(from)"
            )
        )
        if let reason, !reason.isEmpty {
            events.append(TaskEvent(taskID: task.id, kind: .delayRecorded, at: now, detail: reason))
        }
        return TaskMutation(task: updated, events: events)
    }

    public func changePriority(_ task: WorkTask, to priority: Priority, at now: Date) -> TaskMutation {
        guard task.priority != priority else { return TaskMutation(task: task, events: []) }
        var updated = task
        updated.priority = priority
        updated.updatedAt = now
        return TaskMutation(
            task: updated,
            events: [
                TaskEvent(
                    taskID: task.id,
                    kind: .priorityChanged,
                    at: now,
                    detail: "\(task.priority.title) → \(priority.title)"
                ),
            ]
        )
    }

    public func recordDelay(_ task: WorkTask, reason: String, at now: Date) -> TaskMutation {
        var updated = task
        updated.delayReason = reason
        updated.updatedAt = now
        return TaskMutation(
            task: updated,
            events: [TaskEvent(taskID: task.id, kind: .delayRecorded, at: now, detail: reason)]
        )
    }
}

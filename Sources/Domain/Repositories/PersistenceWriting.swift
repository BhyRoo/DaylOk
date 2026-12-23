import Foundation

/// A condition the store verifies *inside* the write transaction, after the
/// change set has been applied and before it is committed. If it does not
/// hold, the whole change set is rolled back and `PreconditionFailed` is
/// thrown.
///
/// This is how rules that depend on concurrent state (e.g. "at most N tasks
/// run at once") stay true even when two writes race each other: the check and
/// the write are one atomic step.
public enum WritePrecondition: Hashable, Sendable {
    /// At most `limit` work sessions are open once the change set is applied.
    case openSessionsAtMost(Int)
    /// The task has at most one open work session once the change set is applied.
    case singleOpenSession(TaskID)
}

/// Thrown by `PersistenceWriting.commit(_:)` when a `WritePrecondition` did
/// not hold. Nothing from the change set was written.
public struct PreconditionFailed: Error, Equatable, Sendable {
    public let precondition: WritePrecondition

    public init(_ precondition: WritePrecondition) {
        self.precondition = precondition
    }
}

/// One unit of work: everything a single user action changes, written in one
/// transaction (Unit of Work pattern).
///
/// Services build a `ChangeSet`, then hand it to `PersistenceWriting.commit`.
/// Collecting the change as a value keeps the steps of an action (status,
/// timeline, sessions, plan) from ever being persisted half-way.
public struct ChangeSet: Sendable {
    public var tasks: [WorkTask]
    public var events: [TaskEvent]
    public var sessions: [WorkSession]
    public var notes: [Note]
    public var plans: [DailyPlan]
    public var templates: [RecurrenceTemplate]
    public var reminders: [Reminder]
    /// Tasks whose *undelivered* reminders are removed.
    public var clearRemindersFor: [TaskID]
    /// Tasks removed entirely (their sessions, events, reminders and
    /// attachment rows cascade). Applied after every upsert.
    public var deletedTaskIDs: [TaskID]
    public var checklist: [ChecklistItem] = []
    public var deletedChecklistIDs: [ChecklistItemID] = []
    public var habits: [Habit] = []
    public var deletedHabitIDs: [HabitID] = []
    public var habitChecks: [HabitCheck] = []
    public var removedHabitChecks: [HabitCheck] = []
    public var projects: [Project] = []
    public var deletedProjectIDs: [ProjectID] = []
    public var captures: [ScreenCapture] = []
    /// Verified inside the transaction, after the writes above.
    public var preconditions: [WritePrecondition]

    public init(
        tasks: [WorkTask] = [],
        events: [TaskEvent] = [],
        sessions: [WorkSession] = [],
        notes: [Note] = [],
        plans: [DailyPlan] = [],
        templates: [RecurrenceTemplate] = [],
        reminders: [Reminder] = [],
        clearRemindersFor: [TaskID] = [],
        deletedTaskIDs: [TaskID] = [],
        preconditions: [WritePrecondition] = []
    ) {
        self.tasks = tasks
        self.events = events
        self.sessions = sessions
        self.notes = notes
        self.plans = plans
        self.templates = templates
        self.reminders = reminders
        self.clearRemindersFor = clearRemindersFor
        self.deletedTaskIDs = deletedTaskIDs
        self.preconditions = preconditions
    }

    public var isEmpty: Bool {
        tasks.isEmpty && events.isEmpty && sessions.isEmpty && notes.isEmpty
            && plans.isEmpty && templates.isEmpty && reminders.isEmpty
            && clearRemindersFor.isEmpty && deletedTaskIDs.isEmpty
            && checklist.isEmpty && deletedChecklistIDs.isEmpty && habits.isEmpty && deletedHabitIDs.isEmpty
            && habitChecks.isEmpty && removedHabitChecks.isEmpty && projects.isEmpty && deletedProjectIDs.isEmpty && captures.isEmpty
    }

    /// Adds a lifecycle mutation together with the session bookkeeping it
    /// implies: closing `runningSession` when the task stops, opening a new
    /// session when it starts.
    public mutating func record(
        _ mutation: TaskMutation,
        runningSession: WorkSession? = nil,
        now: Date,
        note: String? = nil
    ) {
        tasks.append(mutation.task)
        events.append(contentsOf: mutation.events)
        if mutation.stopsSession, var session = runningSession, session.isRunning {
            session.endedAt = now
            if let note { session.note = note }
            sessions.append(session)
        }
        if mutation.startsSession {
            sessions.append(WorkSession(taskID: mutation.task.id, startedAt: now))
        }
    }

    /// Appends everything in `other` to this change set.
    public mutating func merge(_ other: ChangeSet) {
        tasks += other.tasks
        events += other.events
        sessions += other.sessions
        notes += other.notes
        plans += other.plans
        templates += other.templates
        reminders += other.reminders
        clearRemindersFor += other.clearRemindersFor
        deletedTaskIDs += other.deletedTaskIDs
        checklist += other.checklist
        deletedChecklistIDs += other.deletedChecklistIDs
        habits += other.habits
        deletedHabitIDs += other.deletedHabitIDs
        habitChecks += other.habitChecks
        removedHabitChecks += other.removedHabitChecks
        projects += other.projects
        deletedProjectIDs += other.deletedProjectIDs
        captures += other.captures
        preconditions += other.preconditions
    }
}

/// The atomic write surface the services need.
///
/// Declaring it as a protocol here keeps `Services` testable with an
/// in-memory double and leaves the SQLite implementation free to change.
/// Every write goes through the single requirement `commit(_:)`.
public protocol PersistenceWriting: Sendable {
    /// Persists the whole change set in one transaction, or nothing at all.
    func commit(_ changes: ChangeSet) async throws
}

extension PersistenceWriting {
    /// Convenience for call sites that write a few entity kinds at once.
    /// Builds a `ChangeSet`; it never calls itself.
    public func commit(
        tasks: [WorkTask] = [],
        events: [TaskEvent] = [],
        sessions: [WorkSession] = [],
        notes: [Note] = [],
        plans: [DailyPlan] = [],
        templates: [RecurrenceTemplate] = [],
        reminders: [Reminder] = [],
        clearRemindersFor clearReminderTaskIDs: [TaskID] = []
    ) async throws {
        try await commit(
            ChangeSet(
                tasks: tasks,
                events: events,
                sessions: sessions,
                notes: notes,
                plans: plans,
                templates: templates,
                reminders: reminders,
                clearRemindersFor: clearReminderTaskIDs
            )
        )
    }

    /// Applies a domain mutation together with the session bookkeeping it implies.
    public func apply(
        _ mutation: TaskMutation,
        runningSession: WorkSession?,
        now: Date,
        note: String? = nil
    ) async throws {
        var changes = ChangeSet()
        changes.record(mutation, runningSession: runningSession, now: now, note: note)
        try await commit(changes)
    }
}

import Foundation
import os
import Domain

/// Everything the UI can change about a task flows through this service.
///
/// It owns the sequencing — domain rules decide *what* changes, the repository
/// writes it atomically, and reminders are re-planned afterwards — so no view
/// has to remember the three steps.
public struct TaskService: Sendable {
    private let logger = Logger(subsystem: "com.kynora.app", category: "tasks")
    private let tasks: any TaskRepository
    private let categories: any CategoryRepository
    private let sessions: any WorkSessionRepository
    private let events: any TaskEventRepository
    private let notes: any NoteRepository
    private let templates: any TemplateRepository
    private let writer: any PersistenceWriting
    private let reminders: any ReminderPlanning
    private let attachments: any AttachmentStoring
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding
    private let trash: TrashPolicy
    /// A fixed policy (tests); `nil` follows `AppSettings.maxRunningTasks`.
    private let fixedConcurrency: ConcurrencyPolicy?

    public init(
        tasks: any TaskRepository,
        categories: any CategoryRepository,
        sessions: any WorkSessionRepository,
        events: any TaskEventRepository,
        notes: any NoteRepository,
        templates: any TemplateRepository,
        writer: any PersistenceWriting,
        reminders: any ReminderPlanning,
        attachments: any AttachmentStoring,
        timeSource: any TimeSource,
        settings: any SettingsProviding,
        concurrency: ConcurrencyPolicy? = nil,
        trash: TrashPolicy = .default
    ) {
        self.tasks = tasks
        self.categories = categories
        self.sessions = sessions
        self.events = events
        self.notes = notes
        self.templates = templates
        self.writer = writer
        self.reminders = reminders
        self.attachments = attachments
        self.timeSource = timeSource
        self.settings = settings
        self.fixedConcurrency = concurrency
        self.trash = trash
    }

    /// The running-task rule in force right now: the user's setting unless a
    /// fixed policy was injected.
    private var concurrency: ConcurrencyPolicy {
        let range = AppSettings.runningTaskLimitRange
        return fixedConcurrency ?? ConcurrencyPolicy(
            limit: min(max(settings.current.maxRunningTasks, range.lowerBound), range.upperBound)
        )
    }

    /// How many tasks may run at once.
    public var maxRunningTasks: Int { concurrency.limit }

    private var lifecycle: TaskLifecycle { TaskLifecycle(calendar: timeSource.calendar) }

    // MARK: - Capture

    /// Suggests the fields the user did not type, from their own history.
    public func suggestion(for input: String, recommendations: [RecurrenceRecommendation] = []) async throws -> TaskSuggestion {
        let engine = TaskSuggestionEngine(settings: settings.current, calendar: timeSource.calendar)
        let history = try await tasks.tasks(
            matching: TaskQuery(sort: .updatedAt, ascending: false, limit: 400)
        )
        let parsedTitle = NaturalInputParser(calendar: timeSource.calendar).parse(input, now: timeSource.now).title
        let similar = engine.similarTasks(to: parsedTitle, in: history).filter { $0.status == .completed }
        let now = timeSource.now
        let logged = similar.isEmpty ? [:] : try await sessions.sessions(taskIDs: similar.map(\.id))
            .reduce(into: [TaskID: Int]()) { $0[$1.taskID, default: 0] += $1.seconds(now: now) }
        return engine.suggest(
            input: input,
            history: history,
            categories: try await categories.all(includeArchived: false),
            recommendations: recommendations,
            actualMinutes: logged.mapValues { $0 / 60 },
            now: now
        )
    }

    /// Creates a task from a suggestion the user accepted (possibly edited).
    @discardableResult
    public func create(from suggestion: TaskSuggestion, status: TaskStatus? = nil) async throws -> WorkTask {
        let title = suggestion.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw DomainError.invalidInput("A task needs a title.") }
        let now = timeSource.now

        var task = WorkTask(
            title: title,
            categoryID: suggestion.categoryID,
            categoryNameSnapshot: try await categoryName(suggestion.categoryID),
            priority: suggestion.priority,
            status: status ?? (suggestion.plannedDay == nil ? .backlog : .planned),
            plannedDay: suggestion.plannedDay,
            scheduledStartMinutes: suggestion.startMinutes,
            dueAt: suggestion.dueDate,
            estimatedMinutes: suggestion.estimateMinutes,
            recurrence: suggestion.recurrence,
            createdAt: now,
            updatedAt: now
        )

        var createdTemplates: [RecurrenceTemplate] = []
        if let rule = suggestion.recurrence {
            // A recurring capture becomes a template so future occurrences are
            // generated; this first task is its first occurrence.
            let template = RecurrenceTemplate(
                title: title,
                categoryID: suggestion.categoryID,
                priority: suggestion.priority,
                estimatedMinutes: suggestion.estimateMinutes,
                rule: try rule.validated(),
                scheduledStartMinutes: suggestion.startMinutes,
                source: .manual,
                lastGeneratedDay: suggestion.plannedDay,
                createdAt: now
            )
            task.templateID = template.id
            task.occurrenceKey = suggestion.plannedDay.map { String($0.value) }
            createdTemplates.append(template)
        }

        try await writer.commit(
            tasks: [task],
            events: [TaskEvent(taskID: task.id, kind: .created, at: now, toStatus: task.status)],
            templates: createdTemplates
        )
        await reminders.reschedule(for: task)
        logger.info("Captured task \(task.id.rawValue, privacy: .public)")
        return task
    }

    /// Turns a calendar event into a planned task at the event's time, so a
    /// meeting is part of the day's plan and workload. Adding the same event
    /// twice returns the task that already exists.
    @discardableResult
    public func addCalendarEvent(_ event: CalendarEvent) async throws -> WorkTask {
        let existing = try await tasks.tasks(matching: TaskQuery(calendarEventIDs: [event.id]))
        if let task = existing.first { return task }

        let calendar = timeSource.calendar
        let now = timeSource.now
        let meeting = try await categories.all(includeArchived: false)
            .first { $0.name.caseInsensitiveCompare("Meeting") == .orderedSame }
        var details: [String] = [String(localized: "From calendar: \(event.calendarTitle)")]
        if let location = event.location { details.append(String(localized: "Location: \(location)")) }
        if let organizer = event.organizer { details.append(String(localized: "Organizer: \(organizer)")) }
        if let url = event.url { details.append(url.absoluteString) }
        if let notes = event.notes { details.append("\n" + notes) }

        let task = WorkTask(
            title: event.title,
            details: details.joined(separator: "\n"),
            categoryID: meeting?.id,
            categoryNameSnapshot: meeting?.name,
            priority: event.needsResponse ? .high : .medium,
            status: .planned,
            plannedDay: calendar.epochDay(for: event.start),
            scheduledStartMinutes: event.isAllDay ? nil : calendar.minutesFromMidnight(event.start),
            estimatedMinutes: event.isAllDay ? nil : max(5, event.durationMinutes),
            createdAt: now,
            updatedAt: now,
            calendarEventID: event.id
        )
        try await writer.commit(
            tasks: [task],
            events: [TaskEvent(
                taskID: task.id, kind: .created, at: now, toStatus: task.status,
                detail: String(localized: "Added from calendar")
            )]
        )
        await reminders.reschedule(for: task)
        return task
    }

    /// One-line capture: parse, suggest, create.
    @discardableResult
    public func quickCapture(_ input: String) async throws -> WorkTask {
        try await create(from: try await suggestion(for: input))
    }

    // MARK: - Editing

    /// Applies the user's edits. Only the fields in `TaskPatch` can change;
    /// a new day or priority is routed through `TaskLifecycle` so the timeline
    /// records it.
    @discardableResult
    public func edit(_ taskID: TaskID, _ patch: TaskPatch) async throws -> WorkTask {
        let original = try await require(taskID)
        guard !patch.isEmpty else { return original }
        let now = timeSource.now
        var task = original
        var events: [TaskEvent] = []

        if let title = patch.title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw DomainError.invalidInput("A task needs a title.") }
            task.title = trimmed
        }
        if let details = patch.details { task.details = details }
        if let categoryID = patch.categoryID {
            task.categoryID = categoryID
            task.categoryNameSnapshot = try await categoryName(categoryID)
        }
        if let minutes = patch.scheduledStartMinutes { task.scheduledStartMinutes = minutes }
        if let dueAt = patch.dueAt { task.dueAt = dueAt }
        if let estimate = patch.estimatedMinutes { task.estimatedMinutes = estimate }
        if let points = patch.points { task.points = points.map { max(0, $0) } }
        if let projectID = patch.projectID { task.projectID = projectID }
        if let priority = patch.priority {
            let mutation = lifecycle.changePriority(task, to: priority, at: now)
            task = mutation.task
            events += mutation.events
        }
        if let plannedDay = patch.plannedDay, plannedDay != task.plannedDay {
            let mutation = if let day = plannedDay {
                try lifecycle.reschedule(task, to: day, at: now)
            } else {
                try lifecycle.unplan(task, at: now)
            }
            task = mutation.task
            events += mutation.events
        }

        guard task != original else { return original }
        task.updatedAt = now
        try await writer.commit(tasks: [task], events: events)
        await reminders.reschedule(for: task)
        return task
    }

    /// Saves the editable fields of `task` (see `TaskPatch`); status and
    /// lifecycle fields on the passed value are ignored.
    @available(*, deprecated, message: "Use edit(_:_:) with a TaskPatch.")
    public func update(_ task: WorkTask) async throws {
        let stored = try await require(task.id)
        try await edit(task.id, TaskPatch(from: stored, to: task))
    }

    // MARK: - Trash

    /// Moves a task to the Trash. A running task is paused first (its work
    /// session is closed), and its reminders are cancelled; everything else —
    /// status, plan, notes, history — is kept so a restore is exact.
    @discardableResult
    public func moveToTrash(_ taskID: TaskID) async throws -> WorkTask {
        let task = try await require(taskID)
        let mutation = try trashMutation(task, at: timeSource.now)
        var changes = ChangeSet()
        changes.record(mutation, runningSession: try await runningSession(of: taskID), now: timeSource.now)

        await reminders.cancel(taskID: taskID)
        do {
            try await writer.commit(changes)
        } catch {
            await reminders.reschedule(for: task)
            throw error
        }
        return mutation.task
    }

    private func trashMutation(_ task: WorkTask, at now: Date) throws -> TaskMutation {
        var mutation = task.status == .inProgress
            ? try lifecycle.pause(task, at: now, note: "Moved to Trash")
            : TaskMutation(task: task, events: [])
        mutation.task.deletedAt = now
        mutation.task.updatedAt = now
        mutation.events.append(TaskEvent(taskID: task.id, kind: .movedToTrash, at: now))
        return mutation
    }

    private func runningSession(of taskID: TaskID) async throws -> WorkSession? {
        try await sessions.runningSessions().last { $0.taskID == taskID }
    }

    // MARK: - Many tasks at once

    /// Applies `action` to every task it fits, in one transaction: all of
    /// them change, or none. Returns the changed tasks.
    @discardableResult
    public func perform(_ action: BulkAction, on ids: [TaskID]) async throws -> [WorkTask] {
        let found = try await tasks.tasks(ids: ids).filter(action.applies)
        guard !found.isEmpty else { return [] }
        if action == .deletePermanently {
            _ = try await deletePermanently(found.map(\.id))
            return found
        }

        let now = timeSource.now
        let open = Dictionary(
            try await sessions.runningSessions().map { ($0.taskID, $0) }, uniquingKeysWith: { _, last in last }
        )
        var nextOrder = 0
        if case let .plan(day) = action {
            nextOrder = (try await tasks.tasks(matching: .planned(on: day)).map(\.planOrder).max() ?? -1) + 1
        }
        var newCategoryName: String?
        if case let .changeCategory(id) = action { newCategoryName = try await categoryName(id) }

        var changes = ChangeSet()
        for task in found {
            var mutation = TaskMutation(task: task, events: [])
            switch action {
            case .moveToTrash:
                mutation = try trashMutation(task, at: now)
            case let .plan(day):
                guard task.plannedDay != day else { continue }
                mutation = try lifecycle.reschedule(
                    task, to: day, at: now, isCarryOver: task.plannedDay.map { $0 < day } ?? false
                )
                mutation.task.planOrder = nextOrder
                nextOrder += 1
            case .moveToBacklog:
                mutation = try lifecycle.unplan(task, at: now)
            case let .changePriority(priority):
                mutation = lifecycle.changePriority(task, to: priority, at: now)
            case let .changeCategory(id):
                mutation.task.categoryID = id
                mutation.task.categoryNameSnapshot = newCategoryName
                mutation.task.updatedAt = now
            case .complete:
                mutation = try lifecycle.complete(task, at: now)
            case .reopen:
                mutation = try lifecycle.transition(task, to: .planned, at: now, detail: "Reopened")
            case .restoreFromTrash:
                mutation.task.deletedAt = nil
                mutation.task.updatedAt = now
                mutation.events = [TaskEvent(taskID: task.id, kind: .restoredFromTrash, at: now)]
            case .deletePermanently:
                continue
            }
            changes.record(mutation, runningSession: open[task.id], now: now)
        }
        guard !changes.isEmpty else { return [] }
        try await writer.commit(changes)
        for task in changes.tasks {
            if task.isTrashed || !task.status.isOpen {
                await reminders.cancel(taskID: task.id)
            } else {
                await reminders.reschedule(for: task)
            }
        }
        logger.info("Bulk change of \(changes.tasks.count) task(s)")
        return changes.tasks
    }

    /// Takes a task out of the Trash exactly as it was when it was deleted
    /// (a task that was running comes back paused) and replans its reminders.
    @discardableResult
    public func restoreFromTrash(_ taskID: TaskID) async throws -> WorkTask {
        guard var task = try await tasks.task(id: taskID) else {
            throw DomainError.notFound(entity: "Task", id: taskID.rawValue)
        }
        guard task.isTrashed else { return task }
        let now = timeSource.now
        task.deletedAt = nil
        task.updatedAt = now
        try await writer.commit(ChangeSet(
            tasks: [task],
            events: [TaskEvent(taskID: taskID, kind: .restoredFromTrash, at: now)]
        ))
        await reminders.reschedule(for: task)
        return task
    }

    /// Every task in the Trash, most recently deleted first.
    public func trashedTasks() async throws -> [WorkTask] {
        try await tasks.tasks(matching: .trashed())
    }

    /// Permanently deletes everything in the Trash. Returns how many tasks
    /// were removed.
    @discardableResult
    public func emptyTrash() async throws -> Int {
        try await deletePermanently(try await trashedTasks().map(\.id))
    }

    /// Permanently deletes tasks that have been in the Trash longer than the
    /// trash policy allows. Run at launch.
    @discardableResult
    public func purgeExpiredTrash() async throws -> Int {
        let now = timeSource.now
        let calendar = timeSource.calendar
        let expired = try await trashedTasks().filter { task in
            task.deletedAt.map { trash.isExpired(deletedAt: $0, now: now, calendar: calendar) } ?? false
        }
        return try await deletePermanently(expired.map(\.id))
    }

    /// When a task in the Trash will be deleted for good.
    public func trashExpiry(for task: WorkTask) -> Date? {
        task.deletedAt.map { trash.expiry(deletedAt: $0, calendar: timeSource.calendar) }
    }

    private func deletePermanently(_ ids: [TaskID]) async throws -> Int {
        guard !ids.isEmpty else { return 0 }
        for id in ids { await reminders.cancel(taskID: id) }
        try await writer.commit(ChangeSet(deletedTaskIDs: ids))
        for id in ids { try? await attachments.deleteAll(for: id) }
        logger.info("Permanently deleted \(ids.count) task(s) from the Trash")
        return ids.count
    }

    /// Deletes a task permanently, skipping the Trash: its sessions, events,
    /// reminders and attachments go with it. Prefer `moveToTrash(_:)` for
    /// anything the user does by hand.
    public func delete(_ taskID: TaskID) async throws {
        guard let task = try await tasks.task(id: taskID) else { return }
        await reminders.cancel(taskID: taskID)
        do {
            try await writer.commit(ChangeSet(deletedTaskIDs: [taskID]))
        } catch {
            await reminders.reschedule(for: task)
            throw error
        }
        // The database cascades the attachment rows on its own; this is what
        // cleans up the actual files so nothing is left orphaned on disk.
        try? await attachments.deleteAll(for: taskID)
    }

    // MARK: - Attachments

    public func attachments(for taskID: TaskID) async throws -> [TaskAttachment] {
        try await attachments.attachments(taskID: taskID)
    }

    @discardableResult
    public func addAttachment(
        _ taskID: TaskID,
        fileURL: URL,
        kind: TaskAttachment.Kind? = nil
    ) async throws -> TaskAttachment {
        let attachment = try await attachments.addFile(taskID: taskID, from: fileURL, kind: kind)
        try await writer.commit(
            events: [TaskEvent(taskID: taskID, kind: .progressNote, at: timeSource.now, detail: "Added \(attachment.displayName)")]
        )
        return attachment
    }

    @discardableResult
    public func addAttachment(
        _ taskID: TaskID,
        data: Data,
        displayName: String,
        kind: TaskAttachment.Kind
    ) async throws -> TaskAttachment {
        let attachment = try await attachments.addData(taskID: taskID, data: data, displayName: displayName, kind: kind)
        try await writer.commit(
            events: [TaskEvent(taskID: taskID, kind: .progressNote, at: timeSource.now, detail: "Added \(attachment.displayName)")]
        )
        return attachment
    }

    public func removeAttachment(_ attachment: TaskAttachment) async throws {
        try await attachments.delete(attachment)
    }

    // MARK: - Execution

    /// Starts (or resumes) a task.
    ///
    /// Up to `maxRunningTasks` tasks may run at once. When that many are
    /// already running, the call fails with `RunningLimitReached` unless
    /// `stopping` names one of them: that task is paused and this one started
    /// in the same commit. The limit is verified inside the write transaction,
    /// so two concurrent starts can never exceed it.
    @discardableResult
    public func start(_ taskID: TaskID, stopping stopTaskID: TaskID? = nil) async throws -> WorkTask {
        let task = try await require(taskID)
        let open = try await sessions.runningSessions()

        switch concurrency.decide(starting: taskID, running: open.map(\.taskID), stopping: stopTaskID) {
        case .alreadyRunning:
            return task
        case let .stoppingNotRunning(id):
            throw DomainError.conflict("Task \(id.rawValue) is not running, so it cannot be stopped to make room.")
        case let .limitReached(running):
            throw try await limitReached(running)
        case let .start(stopping):
            let now = timeSource.now
            var changes = ChangeSet(preconditions: [
                .openSessionsAtMost(concurrency.limit),
                .singleOpenSession(taskID),
            ])
            if let stopping {
                let other = try await require(stopping)
                changes.record(
                    try lifecycle.pause(other, at: now),
                    runningSession: open.last { $0.taskID == stopping },
                    now: now
                )
            }
            let mutation = try startMutation(task, at: now)
            changes.record(mutation, now: now)

            do {
                try await writer.commit(changes)
            } catch let failure as PreconditionFailed {
                switch failure.precondition {
                case .singleOpenSession:
                    // A concurrent start of this same task won the race.
                    return try await require(taskID)
                case .openSessionsAtMost:
                    let running = try await sessions.runningSessions().map(\.taskID)
                    throw try await limitReached(running)
                }
            }
            // Includes a task paused to make room: its nudges changed too.
            for task in changes.tasks { await reminders.reschedule(for: task) }
            return mutation.task
        }
    }

    /// The mutation that opens a session for `task`. A task left `.inProgress`
    /// without an open session (e.g. after a crash) gets a fresh session
    /// rather than being treated as already running.
    private func startMutation(_ task: WorkTask, at now: Date) throws -> TaskMutation {
        guard task.status == .inProgress else { return try lifecycle.start(task, at: now) }
        var resumed = task
        resumed.updatedAt = now
        return TaskMutation(
            task: resumed,
            events: [TaskEvent(taskID: task.id, kind: .sessionStarted, at: now)],
            startsSession: true
        )
    }

    private func limitReached(_ runningIDs: [TaskID]) async throws -> RunningLimitReached {
        var seen = Set<TaskID>()
        let ids = runningIDs.filter { seen.insert($0).inserted }
        let byID = Dictionary(uniqueKeysWithValues: try await tasks.tasks(ids: ids).map { ($0.id, $0) })
        let running = ids.compactMap { byID[$0] }
        return RunningLimitReached(limit: concurrency.limit, running: running)
    }

    @discardableResult
    public func pause(_ taskID: TaskID, note: String? = nil) async throws -> WorkTask {
        let task = try await stop(taskID, using: { try lifecycle.pause($0, at: $1, note: note) }, note: note)
        await reminders.reschedule(for: task)
        return task
    }

    @discardableResult
    public func complete(_ taskID: TaskID, note: String? = nil) async throws -> WorkTask {
        let task = try await stop(taskID, using: { try lifecycle.complete($0, at: $1, note: note) }, note: note)
        await reminders.cancel(taskID: taskID)
        return task
    }

    @discardableResult
    public func cancel(_ taskID: TaskID, reason: String?) async throws -> WorkTask {
        let task = try await stop(taskID, using: { try lifecycle.cancel($0, at: $1, reason: reason) }, note: reason)
        await reminders.cancel(taskID: taskID)
        return task
    }

    @discardableResult
    public func reopen(_ taskID: TaskID) async throws -> WorkTask {
        let task = try await require(taskID)
        let mutation = try lifecycle.transition(task, to: .planned, at: timeSource.now, detail: "Reopened")
        try await writer.commit(ChangeSet(tasks: [mutation.task], events: mutation.events))
        await reminders.reschedule(for: mutation.task)
        return mutation.task
    }

    private func stop(
        _ taskID: TaskID,
        using transform: (WorkTask, Date) throws -> TaskMutation,
        note: String?
    ) async throws -> WorkTask {
        let task = try await require(taskID)
        let now = timeSource.now
        // Several tasks may be running: close the session of *this* task.
        let running = try await sessions.runningSessions().last { $0.taskID == taskID }
        let mutation = try transform(task, now)
        try await writer.apply(
            mutation,
            runningSession: running,
            now: now,
            note: note
        )
        return mutation.task
    }

    // MARK: - Notes, timeline, scheduling

    public func addProgressNote(_ taskID: TaskID, body: String) async throws {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let now = timeSource.now
        try await writer.commit(
            events: [TaskEvent(taskID: taskID, kind: .progressNote, at: now, detail: trimmed)],
            notes: [Note(taskID: taskID, day: timeSource.epochDay(now), kind: .progress, body: trimmed, createdAt: now)]
        )
    }

    public func setProgress(_ taskID: TaskID, percent: Int) async throws {
        var task = try await require(taskID)
        task.completionPercent = min(100, max(0, percent))
        task.updatedAt = timeSource.now
        try await writer.commit(tasks: [task])
    }

    @discardableResult
    public func reschedule(
        _ taskID: TaskID,
        to day: EpochDay,
        reason: String? = nil,
        isCarryOver: Bool = false
    ) async throws -> WorkTask {
        let task = try await require(taskID)
        let mutation = try lifecycle.reschedule(
            task,
            to: day,
            at: timeSource.now,
            reason: reason,
            isCarryOver: isCarryOver
        )
        try await writer.commit(tasks: [mutation.task], events: mutation.events)
        await reminders.reschedule(for: mutation.task)
        return mutation.task
    }

    @discardableResult
    public func changePriority(_ taskID: TaskID, to priority: Priority) async throws -> WorkTask {
        let task = try await require(taskID)
        let mutation = lifecycle.changePriority(task, to: priority, at: timeSource.now)
        try await writer.commit(tasks: [mutation.task], events: mutation.events)
        await reminders.reschedule(for: mutation.task)
        return mutation.task
    }

    public func recordDelay(_ taskID: TaskID, reason: String) async throws {
        let task = try await require(taskID)
        let mutation = lifecycle.recordDelay(task, reason: reason, at: timeSource.now)
        try await writer.commit(tasks: [mutation.task], events: mutation.events)
    }

    public func timeline(_ taskID: TaskID) async throws -> [TaskEvent] {
        try await events.events(taskID: taskID)
    }

    public func sessions(for taskID: TaskID) async throws -> [WorkSession] {
        try await sessions.sessions(taskID: taskID)
    }

    /// Sessions for many tasks in one query, grouped by task.
    public func sessions(for taskIDs: [TaskID]) async throws -> [TaskID: [WorkSession]] {
        Dictionary(grouping: try await sessions.sessions(taskIDs: taskIDs), by: \.taskID)
    }

    public func notes(for taskID: TaskID) async throws -> [Note] {
        try await notes.notes(taskID: taskID)
    }

    /// The most recently started running task.
    public func runningTask() async throws -> (task: WorkTask, session: WorkSession)? {
        try await runningTasks().last
    }

    /// Every running task with its open session, oldest first.
    public func runningTasks() async throws -> [(task: WorkTask, session: WorkSession)] {
        let open = try await sessions.runningSessions()
        let byID = Dictionary(
            try await tasks.tasks(ids: open.map(\.taskID)).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return open.compactMap { session in byID[session.taskID].map { ($0, session) } }
    }

    // MARK: - Helpers

    /// A live task, for any action that changes it. A task in the Trash has
    /// to be restored before it can be started, edited or planned.
    private func require(_ taskID: TaskID) async throws -> WorkTask {
        guard let task = try await tasks.task(id: taskID) else {
            throw DomainError.notFound(entity: "Task", id: taskID.rawValue)
        }
        guard !task.isTrashed else {
            throw DomainError.conflict("“\(task.title)” is in the Trash. Restore it first.")
        }
        return task
    }

    private func categoryName(_ id: CategoryID?) async throws -> String? {
        guard let id else { return nil }
        return try await categories.category(id: id)?.name
    }
}

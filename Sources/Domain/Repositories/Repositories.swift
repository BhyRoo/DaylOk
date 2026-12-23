import Foundation

/// Query description for task lookups. Keeping this a value type lets the UI
/// express what it wants without knowing anything about SQL.
public struct TaskQuery: Hashable, Sendable {
    public enum Sort: Hashable, Sendable {
        case planOrder
        case priority
        case dueDate
        case createdAt
        case updatedAt
        case deletedAt
    }

    /// Whether trashed tasks are part of the result.
    public enum TrashFilter: Hashable, Sendable {
        /// Live tasks only — what every normal screen and engine sees.
        case excluded
        /// Only tasks in the Trash.
        case only
        /// Everything.
        case included
    }

    public var statuses: Set<TaskStatus>?
    public var categoryIDs: Set<CategoryID>?
    public var priorities: Set<Priority>?
    public var plannedDayRange: ClosedRange<Int>?
    public var unplannedOnly: Bool
    public var searchText: String?
    public var templateID: TemplateID?
    public var sort: Sort
    public var ascending: Bool
    public var limit: Int?
    public var trash: TrashFilter
    /// Only tasks created from these calendar events.
    public var calendarEventIDs: Set<String>?
    public var projectID: ProjectID?

    public init(
        statuses: Set<TaskStatus>? = nil,
        categoryIDs: Set<CategoryID>? = nil,
        priorities: Set<Priority>? = nil,
        plannedDayRange: ClosedRange<Int>? = nil,
        unplannedOnly: Bool = false,
        searchText: String? = nil,
        templateID: TemplateID? = nil,
        sort: Sort = .updatedAt,
        ascending: Bool = false,
        limit: Int? = nil,
        trash: TrashFilter = .excluded,
        calendarEventIDs: Set<String>? = nil,
        projectID: ProjectID? = nil
    ) {
        self.statuses = statuses
        self.categoryIDs = categoryIDs
        self.priorities = priorities
        self.plannedDayRange = plannedDayRange
        self.unplannedOnly = unplannedOnly
        self.searchText = searchText
        self.templateID = templateID
        self.sort = sort
        self.ascending = ascending
        self.limit = limit
        self.trash = trash
        self.calendarEventIDs = calendarEventIDs
        self.projectID = projectID
    }

    public static func open() -> TaskQuery {
        TaskQuery(statuses: [.backlog, .planned, .inProgress, .paused])
    }

    public static func planned(on day: EpochDay) -> TaskQuery {
        TaskQuery(plannedDayRange: day.value...day.value, sort: .planOrder, ascending: true)
    }

    public static func backlog() -> TaskQuery {
        TaskQuery(statuses: [.backlog], unplannedOnly: true, sort: .createdAt)
    }

    /// Everything in the Trash, most recently deleted first.
    public static func trashed() -> TaskQuery {
        TaskQuery(sort: .deletedAt, trash: .only)
    }
}

public protocol TaskRepository: Sendable {
    func task(id: TaskID) async throws -> WorkTask?
    /// Batch lookup: the tasks with these ids, in the order the ids were given
    /// (unknown ids are skipped, duplicates collapsed). One query instead of N.
    func tasks(ids: [TaskID]) async throws -> [WorkTask]
    func tasks(matching query: TaskQuery) async throws -> [WorkTask]
    func save(_ task: WorkTask) async throws
    func save(_ tasks: [WorkTask]) async throws
    func delete(id: TaskID) async throws
    func count(matching query: TaskQuery) async throws -> Int
    /// Returns existing occurrence keys so recurring generation stays idempotent.
    func occurrenceKeys(templateID: TemplateID) async throws -> Set<String>
}

public protocol CategoryRepository: Sendable {
    func all(includeArchived: Bool) async throws -> [TaskCategory]
    func category(id: CategoryID) async throws -> TaskCategory?
    func save(_ category: TaskCategory) async throws
    /// Detaches tasks (keeping a readable name snapshot) and then removes the category.
    func delete(id: CategoryID) async throws
    /// Repoints every task from `source` to `destination`, then removes `source`.
    func merge(source: CategoryID, into destination: CategoryID) async throws
}

public protocol WorkSessionRepository: Sendable {
    func sessions(taskID: TaskID) async throws -> [WorkSession]
    /// Batch lookup: every session of any of these tasks, oldest first.
    func sessions(taskIDs: [TaskID]) async throws -> [WorkSession]
    func sessions(in range: ClosedRange<Date>) async throws -> [WorkSession]
    /// The most recently started session that is still open.
    func runningSession() async throws -> WorkSession?
    /// Every session that is still open, oldest first.
    func runningSessions() async throws -> [WorkSession]
    func save(_ session: WorkSession) async throws
    func delete(id: SessionID) async throws
}

public protocol TaskEventRepository: Sendable {
    func events(taskID: TaskID) async throws -> [TaskEvent]
    /// Batch lookup: every event of any of these tasks, oldest first.
    func events(taskIDs: [TaskID]) async throws -> [TaskEvent]
    func events(in range: ClosedRange<Date>) async throws -> [TaskEvent]
    func append(_ event: TaskEvent) async throws
}

public protocol NoteRepository: Sendable {
    func notes(taskID: TaskID) async throws -> [Note]
    /// Batch lookup: every note attached to any of these tasks, oldest first.
    func notes(taskIDs: [TaskID]) async throws -> [Note]
    func notes(day: EpochDay) async throws -> [Note]
    func notes(in range: ClosedRange<Int>) async throws -> [Note]
    func search(_ text: String, limit: Int) async throws -> [Note]
    func save(_ note: Note) async throws
    func delete(id: NoteID) async throws
}

public protocol DailyPlanRepository: Sendable {
    func plan(day: EpochDay) async throws -> DailyPlan?
    func plans(in range: ClosedRange<Int>) async throws -> [DailyPlan]
    func save(_ plan: DailyPlan) async throws
}

public protocol TemplateRepository: Sendable {
    func all(includeInactive: Bool) async throws -> [RecurrenceTemplate]
    func template(id: TemplateID) async throws -> RecurrenceTemplate?
    func save(_ template: RecurrenceTemplate) async throws
    func delete(id: TemplateID) async throws
    func decisions() async throws -> [String: RecommendationDecision]
    func recordDecision(signature: String, decision: RecommendationDecision, at: Date) async throws
}

public enum RecommendationDecision: String, Codable, Sendable {
    case accepted
    case dismissed
}

public protocol ReminderRepository: Sendable {
    func pending(before: Date) async throws -> [Reminder]
    func reminders(taskID: TaskID) async throws -> [Reminder]
    /// Batch lookup: every reminder of any of these tasks, by fire time.
    func reminders(taskIDs: [TaskID]) async throws -> [Reminder]
    func save(_ reminder: Reminder) async throws
    func deleteReminders(taskID: TaskID) async throws
    func markDelivered(id: ReminderID, at: Date) async throws
}

public protocol SettingsRepository: Sendable {
    func load() async throws -> AppSettings
    func save(_ settings: AppSettings) async throws
}

/// Metadata only — see `TaskAttachment`. Resolving or writing the actual
/// bytes on disk is `AttachmentService`'s job, not the repository's.
public protocol AttachmentRepository: Sendable {
    func attachments(taskID: TaskID) async throws -> [TaskAttachment]
    /// Batch lookup: every attachment of any of these tasks, oldest first.
    func attachments(taskIDs: [TaskID]) async throws -> [TaskAttachment]
    func save(_ attachment: TaskAttachment) async throws
    func delete(id: AttachmentID) async throws
}

// MARK: - Batch-lookup fallbacks
//
// The SQLite stores answer these with one `IN (…)` query. These defaults keep
// simple test doubles compiling; they are correct but issue one call per id.

private func uniqued(_ ids: [TaskID]) -> [TaskID] {
    var seen = Set<TaskID>()
    return ids.filter { seen.insert($0).inserted }
}

extension TaskRepository {
    public func tasks(ids: [TaskID]) async throws -> [WorkTask] {
        var result: [WorkTask] = []
        for id in uniqued(ids) {
            if let task = try await task(id: id) { result.append(task) }
        }
        return result
    }
}

extension WorkSessionRepository {
    public func sessions(taskIDs: [TaskID]) async throws -> [WorkSession] {
        var result: [WorkSession] = []
        for id in uniqued(taskIDs) { result += try await sessions(taskID: id) }
        return result.sorted { $0.startedAt < $1.startedAt }
    }
}

extension TaskEventRepository {
    public func events(taskIDs: [TaskID]) async throws -> [TaskEvent] {
        var result: [TaskEvent] = []
        for id in uniqued(taskIDs) { result += try await events(taskID: id) }
        return result.sorted { $0.at < $1.at }
    }
}

extension NoteRepository {
    public func notes(taskIDs: [TaskID]) async throws -> [Note] {
        var result: [Note] = []
        for id in uniqued(taskIDs) { result += try await notes(taskID: id) }
        return result.sorted { $0.createdAt < $1.createdAt }
    }
}

extension ReminderRepository {
    public func reminders(taskIDs: [TaskID]) async throws -> [Reminder] {
        var result: [Reminder] = []
        for id in uniqued(taskIDs) { result += try await reminders(taskID: id) }
        return result.sorted { $0.fireAt < $1.fireAt }
    }
}

extension AttachmentRepository {
    public func attachments(taskIDs: [TaskID]) async throws -> [TaskAttachment] {
        var result: [TaskAttachment] = []
        for id in uniqued(taskIDs) { result += try await attachments(taskID: id) }
        return result.sorted { $0.createdAt < $1.createdAt }
    }
}

public protocol ChecklistRepository: Sendable {
    /// In the user's order.
    func items(taskID: TaskID) async throws -> [ChecklistItem]
}

public protocol HabitRepository: Sendable {
    func habits() async throws -> [Habit]
    /// Checks from `day` on; every check when `nil`.
    func checks(since day: EpochDay?) async throws -> [HabitCheck]
}

public protocol ProjectRepository: Sendable {
    /// Active first, soonest target first.
    func projects() async throws -> [Project]
}

public protocol ScreenCaptureRepository: Sendable {
    func captures(in range: ClosedRange<Int>) async throws -> [ScreenCapture]
    func captures(taskID: TaskID) async throws -> [ScreenCapture]
    /// Every capture that still has an image, oldest first.
    func stored() async throws -> [ScreenCapture]
}

/// What Kynora saw in the calendars at the last look (see `CalendarDiffer`).
public protocol CalendarInboxRepository: Sendable {
    func events() async throws -> [SeenEvent]
    func calendars() async throws -> [KnownCalendar]
    /// Replaces everything remembered, in one transaction.
    func replace(events: [SeenEvent], calendars: [KnownCalendar]) async throws
}

/// Read access to the user's calendars. The EventKit implementation lives in
/// Services; tests and screenshots use a fixed list of events.
public protocol CalendarEventSource: Sendable {
    func access() async -> CalendarAccess
    /// Asks the user (once) for permission; returns the resulting access.
    func requestAccess() async throws -> CalendarAccess
    func calendars() async -> [CalendarInfo]
    /// Every event occurrence overlapping `start..<end`, across all calendars.
    func events(from start: Date, to end: Date) async throws -> [CalendarEvent]
    /// Emits whenever the calendar database changes (a new invitation, a
    /// moved meeting, a sync from another device).
    func changes() -> AsyncStream<Void>
}

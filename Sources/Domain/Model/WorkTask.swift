import Foundation

public typealias TaskID = Identifier<WorkTask>

/// The central entity: one unit of work.
///
/// Only `title` is required at capture time. Everything else is suggested,
/// derived or filled in later — recording a task must take seconds.
public struct WorkTask: Identifiable, Hashable, Codable, Sendable {
    public var id: TaskID
    public var title: String
    public var details: String
    public var categoryID: CategoryID?
    /// Preserved so historical records stay readable after a category is deleted.
    public var categoryNameSnapshot: String?
    public var priority: Priority
    public var status: TaskStatus
    /// The day the task is planned for (nil = unplanned, lives in the Backlog).
    public var plannedDay: EpochDay?
    /// Optional wall-clock start on the planned day, as minutes from midnight.
    public var scheduledStartMinutes: Int?
    public var dueAt: Date?
    public var estimatedMinutes: Int?
    public var completionPercent: Int
    public var recurrence: RecurrenceRule?
    public var templateID: TemplateID?
    /// Identifies which occurrence of a recurring template this task is;
    /// unique per template, which makes generation idempotent.
    public var occurrenceKey: String?
    public var planOrder: Int
    public var carriedOverCount: Int
    public var delayReason: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var completedAt: Date?
    public var cancelledAt: Date?
    /// When the task was moved to the Trash; `nil` for every live task.
    /// A trashed task keeps its status, plan and history so it can be
    /// restored exactly as it was.
    public var deletedAt: Date?
    /// The calendar event occurrence this task was created from, if any
    /// (`CalendarEvent.id`). Lets the calendar show the event as "added" and
    /// keeps a meeting from being added twice.
    public var calendarEventID: String?
    /// Weight of the task in story points (1, 2, 3, 5, 8, 13…). Completed
    /// points per day make up the user's velocity.
    public var points: Int?
    public var projectID: ProjectID?

    public init(
        id: TaskID = TaskID(),
        title: String,
        details: String = "",
        categoryID: CategoryID? = nil,
        categoryNameSnapshot: String? = nil,
        priority: Priority = .medium,
        status: TaskStatus = .backlog,
        plannedDay: EpochDay? = nil,
        scheduledStartMinutes: Int? = nil,
        dueAt: Date? = nil,
        estimatedMinutes: Int? = nil,
        completionPercent: Int = 0,
        recurrence: RecurrenceRule? = nil,
        templateID: TemplateID? = nil,
        occurrenceKey: String? = nil,
        planOrder: Int = 0,
        carriedOverCount: Int = 0,
        delayReason: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        completedAt: Date? = nil,
        cancelledAt: Date? = nil,
        deletedAt: Date? = nil,
        calendarEventID: String? = nil,
        points: Int? = nil,
        projectID: ProjectID? = nil
    ) {
        self.id = id
        self.title = title
        self.details = details
        self.categoryID = categoryID
        self.categoryNameSnapshot = categoryNameSnapshot
        self.priority = priority
        self.status = status
        self.plannedDay = plannedDay
        self.scheduledStartMinutes = scheduledStartMinutes
        self.dueAt = dueAt
        self.estimatedMinutes = estimatedMinutes
        self.completionPercent = completionPercent
        self.recurrence = recurrence
        self.templateID = templateID
        self.occurrenceKey = occurrenceKey
        self.planOrder = planOrder
        self.carriedOverCount = carriedOverCount
        self.delayReason = delayReason
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.completedAt = completedAt
        self.cancelledAt = cancelledAt
        self.deletedAt = deletedAt
        self.calendarEventID = calendarEventID
        self.points = points
        self.projectID = projectID
    }
}

extension WorkTask {
    public var isOpen: Bool { status.isOpen }

    /// Whether the task is in the Trash.
    public var isTrashed: Bool { deletedAt != nil }

    /// Planned duration used by every workload calculation.
    public func plannedMinutes(default fallback: Int = 30) -> Int {
        estimatedMinutes ?? fallback
    }

    /// The instant work on this task was expected to start, if it has a time.
    public func scheduledStart(calendar: Calendar) -> Date? {
        guard let plannedDay, let scheduledStartMinutes else { return nil }
        return calendar.date(day: plannedDay, minutesFromMidnight: scheduledStartMinutes)
    }

    public func scheduledEnd(calendar: Calendar) -> Date? {
        guard let start = scheduledStart(calendar: calendar) else { return nil }
        return calendar.date(byAdding: .minute, value: plannedMinutes(), to: start)
    }

    /// Overdue is derived, never stored: a closed task is never overdue, and an
    /// open task is overdue once its **deadline** has passed.
    ///
    /// A task that merely slipped past the day it was planned for is *delayed*,
    /// not overdue — see `isCarryOverCandidate`. Keeping the two apart matters:
    /// a missed deadline is a commitment broken to someone else, a slipped plan
    /// is only a commitment to yourself.
    public func isOverdue(at now: Date, calendar: Calendar) -> Bool {
        guard status.isOpen, let dueAt else { return false }
        return dueAt < now
    }

    /// True when the task was planned for an earlier day and is still open —
    /// it must be carried over or rescheduled, never silently discarded.
    public func isCarryOverCandidate(at now: Date, calendar: Calendar) -> Bool {
        guard status.isOpen, let plannedDay else { return false }
        return plannedDay < calendar.epochDay(for: now)
    }

    public func displayCategoryName(in categories: [CategoryID: TaskCategory]) -> String {
        if let categoryID, let category = categories[categoryID] { return category.name }
        return categoryNameSnapshot ?? "Uncategorised"
    }

    /// Normalised form of the title used to recognise "the same work" across
    /// days when mining recurrence patterns.
    public var titleSignature: String {
        TitleSignature.make(from: title)
    }
}

public enum TitleSignature {
    /// Lowercases, strips punctuation, digits and common date words so that
    /// "Database health check (2026-12-15)" and "database health check"
    /// collapse to the same signature.
    public static func make(from title: String) -> String {
        let lowered = title.lowercased()
        let allowed = lowered.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        let stopWords: Set<String> = [
            "the", "a", "an", "for", "to", "of", "on", "at", "in", "today",
            "tomorrow", "yesterday", "morning", "evening", "daily", "weekly",
            "monthly", "am", "pm",
        ]
        let words = String(allowed)
            .split(separator: " ")
            .map(String.init)
            .filter { word in
                guard word.count > 1 else { return false }
                guard !stopWords.contains(word) else { return false }
                return !word.allSatisfy(\.isNumber)
            }
        return words.joined(separator: " ")
    }
}

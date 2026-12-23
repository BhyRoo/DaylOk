import Foundation
import Domain

/// The fields a user may edit directly on a task.
///
/// Everything else — status, timestamps, sessions, carry-over bookkeeping —
/// only changes through `TaskLifecycle`, so a patch can never move a task to
/// a state the state machine would refuse.
///
/// `nil` means "leave unchanged". For fields that can themselves be empty the
/// type is a double optional: `.some(nil)` clears the value.
public struct TaskPatch: Equatable, Sendable {
    public var title: String?
    public var details: String?
    public var categoryID: CategoryID??
    public var priority: Priority?
    /// Changing the day goes through `TaskLifecycle.reschedule` / `unplan`.
    public var plannedDay: EpochDay??
    public var scheduledStartMinutes: Int??
    public var dueAt: Date??
    public var estimatedMinutes: Int??
    public var points: Int??
    public var projectID: ProjectID??

    public init(
        title: String? = nil,
        details: String? = nil,
        categoryID: CategoryID?? = nil,
        priority: Priority? = nil,
        plannedDay: EpochDay?? = nil,
        scheduledStartMinutes: Int?? = nil,
        dueAt: Date?? = nil,
        estimatedMinutes: Int?? = nil,
        points: Int?? = nil,
        projectID: ProjectID?? = nil
    ) {
        self.title = title
        self.details = details
        self.categoryID = categoryID
        self.priority = priority
        self.plannedDay = plannedDay
        self.scheduledStartMinutes = scheduledStartMinutes
        self.dueAt = dueAt
        self.estimatedMinutes = estimatedMinutes
        self.points = points
        self.projectID = projectID
    }

    /// The editable differences between two versions of the same task. Any
    /// other difference (status, progress, timestamps…) is ignored.
    public init(from old: WorkTask, to new: WorkTask) {
        self.init()
        if new.title != old.title { title = new.title }
        if new.details != old.details { details = new.details }
        if new.categoryID != old.categoryID { categoryID = .some(new.categoryID) }
        if new.priority != old.priority { priority = new.priority }
        if new.plannedDay != old.plannedDay { plannedDay = .some(new.plannedDay) }
        if new.scheduledStartMinutes != old.scheduledStartMinutes {
            scheduledStartMinutes = .some(new.scheduledStartMinutes)
        }
        if new.dueAt != old.dueAt { dueAt = .some(new.dueAt) }
        if new.estimatedMinutes != old.estimatedMinutes { estimatedMinutes = .some(new.estimatedMinutes) }
        if new.points != old.points { points = .some(new.points) }
        if new.projectID != old.projectID { projectID = .some(new.projectID) }
    }

    public var isEmpty: Bool { self == TaskPatch() }
}

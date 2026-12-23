import Foundation
import Domain

/// One action on many tasks at once.
public enum BulkAction: Hashable, Sendable {
    case moveToTrash
    case plan(on: EpochDay)
    case moveToBacklog
    case changePriority(Priority)
    case changeCategory(CategoryID?)
    case complete
    case reopen
    case restoreFromTrash
    case deletePermanently

    /// Whether `task` can take this action; others are left alone.
    public func applies(to task: WorkTask) -> Bool {
        switch self {
        case .restoreFromTrash, .deletePermanently: task.isTrashed
        case _ where task.isTrashed: false
        case .moveToTrash, .changeCategory: true
        case .plan, .changePriority: task.status.isOpen
        case .moveToBacklog: task.status.isOpen && task.plannedDay != nil
        case .complete: task.status.hasStarted
        case .reopen: !task.status.isOpen
        }
    }
}

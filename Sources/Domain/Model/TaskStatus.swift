import Foundation

/// Lifecycle of a task. "Overdue" is deliberately *not* a status: it is derived
/// from dates at read time so it can never go stale while the app is closed.
public enum TaskStatus: String, Codable, CaseIterable, Sendable {
    case inbox
    case planned
    case inProgress
    case paused
    case completed
    case cancelled

    public var title: String {
        switch self {
        case .inbox: "Inbox"
        case .planned: "Planned"
        case .inProgress: "In Progress"
        case .paused: "Paused"
        case .completed: "Completed"
        case .cancelled: "Cancelled"
        }
    }

    public var isOpen: Bool {
        switch self {
        case .inbox, .planned, .inProgress, .paused: true
        case .completed, .cancelled: false
        }
    }

    public var isActive: Bool { self == .inProgress }

    public var symbolName: String {
        switch self {
        case .inbox: "tray"
        case .planned: "calendar"
        case .inProgress: "play.circle.fill"
        case .paused: "pause.circle"
        case .completed: "checkmark.circle.fill"
        case .cancelled: "xmark.circle"
        }
    }

    /// Transitions the domain allows. Anything else is rejected by `TaskLifecycle`.
    public var allowedTransitions: Set<TaskStatus> {
        switch self {
        case .inbox: [.planned, .inProgress, .completed, .cancelled]
        case .planned: [.inbox, .inProgress, .completed, .cancelled]
        case .inProgress: [.paused, .completed, .cancelled, .planned]
        case .paused: [.inProgress, .completed, .cancelled, .planned]
        case .completed: [.planned, .inProgress]   // reopening is allowed, explicitly
        case .cancelled: [.planned, .inbox]
        }
    }
}

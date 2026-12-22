import Foundation

/// Lifecycle of a task. "Overdue" is deliberately *not* a status: it is derived
/// from dates at read time so it can never go stale while the app is closed.
public enum TaskStatus: String, Codable, CaseIterable, Sendable {
    /// Captured but not on any day yet. Stored as "inbox" — the name it had
    /// before the Backlog rename — so existing data keeps its meaning.
    case backlog = "inbox"
    case planned
    case inProgress
    case paused
    case completed
    case cancelled

    public var title: String {
        switch self {
        case .backlog: "Backlog"
        case .planned: "Planned"
        case .inProgress: "In Progress"
        case .paused: "Paused"
        case .completed: "Completed"
        case .cancelled: "Cancelled"
        }
    }

    public var isOpen: Bool {
        switch self {
        case .backlog, .planned, .inProgress, .paused: true
        case .completed, .cancelled: false
        }
    }

    public var isActive: Bool { self == .inProgress }

    public var symbolName: String {
        switch self {
        case .backlog: "tray"
        case .planned: "calendar"
        case .inProgress: "play.circle.fill"
        case .paused: "pause.circle"
        case .completed: "checkmark.circle.fill"
        case .cancelled: "xmark.circle"
        }
    }

    /// Transitions the domain allows. Anything else is rejected by `TaskLifecycle`.
    /// Work has begun (running or paused) — the only states a task can be
    /// completed from.
    public var hasStarted: Bool { self == .inProgress || self == .paused }

    public var allowedTransitions: Set<TaskStatus> {
        switch self {
        // Work is started before it can be completed: completing is only
        // reachable from In progress or Paused.
        case .backlog: [.planned, .inProgress, .cancelled]
        case .planned: [.backlog, .inProgress, .cancelled]
        case .inProgress: [.paused, .completed, .cancelled, .planned]
        case .paused: [.inProgress, .completed, .cancelled, .planned]
        case .completed: [.planned, .inProgress]   // reopening is allowed, explicitly
        case .cancelled: [.planned, .backlog]
        }
    }
}

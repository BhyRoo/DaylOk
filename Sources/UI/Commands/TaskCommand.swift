import Domain

/// Every lifecycle action a view can trigger on one task.
///
/// Views describe *what* the user asked for; `AppModel.run(_:on:)` is the one
/// place that knows *how* — including the running-limit question a start can
/// raise. Before this, start/pause/complete/reopen were re-implemented in the
/// task detail panel, the workload list, the context menu and the menu bar.
public enum TaskCommand: Hashable, Sendable {
    case start
    case pause
    case complete
    case reopen
    case cancel(reason: String?)
    case delete
    case changePriority(Priority)
    case plan(on: EpochDay)
    case removeFromPlan

    /// Start a task that is not running, pause one that is.
    public static func startOrPause(_ task: WorkTask) -> TaskCommand {
        task.status == .inProgress ? .pause : .start
    }

    /// Complete an open task, reopen a finished one.
    public static func toggleCompletion(_ task: WorkTask) -> TaskCommand {
        task.status.isOpen ? .complete : .reopen
    }

    /// Short button title.
    public var title: String {
        switch self {
        case .start: String(localized: "Start")
        case .pause: String(localized: "Pause")
        case .complete: String(localized: "Complete")
        case .reopen: String(localized: "Reopen")
        case .cancel: String(localized: "Cancel task")
        case .delete: String(localized: "Delete")
        case let .changePriority(priority): priority.title
        case .plan: String(localized: "Plan")
        case .removeFromPlan: String(localized: "Move to Inbox")
        }
    }

    /// SF Symbol for buttons and menu items.
    public var symbolName: String {
        switch self {
        case .start: "play.fill"
        case .pause: "pause.fill"
        case .complete: "checkmark"
        case .reopen: "arrow.uturn.backward"
        case .cancel: "xmark.circle"
        case .delete: "trash"
        case .changePriority: "flag"
        case .plan: "calendar.badge.plus"
        case .removeFromPlan: "tray"
        }
    }
}

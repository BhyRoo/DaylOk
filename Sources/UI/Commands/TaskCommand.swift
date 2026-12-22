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
    /// Deleting is reversible: the task goes to the Trash.
    case moveToTrash
    case restoreFromTrash
    /// Skips the Trash; only offered from inside it.
    case deletePermanently
    case changePriority(Priority)
    case plan(on: EpochDay)
    case removeFromPlan

    /// Start a task that is not running, pause one that is.
    public static func startOrPause(_ task: WorkTask) -> TaskCommand {
        task.status == .inProgress ? .pause : .start
    }

    /// The checkbox action: complete started work, reopen finished work.
    /// `nil` for work not started yet — it has to be started first.
    public static func toggleCompletion(_ task: WorkTask) -> TaskCommand? {
        if !task.status.isOpen { return .reopen }
        return task.status.hasStarted ? .complete : nil
    }

    /// The lifecycle buttons a task offers right now, in order. One rule for
    /// every screen: Start first; Complete only once started (with Pause or
    /// Resume); Reopen only once closed. Start and Complete never appear
    /// together.
    public static func actions(for task: WorkTask) -> [TaskCommand] {
        switch task.status {
        case .backlog, .planned: [.start]
        case .inProgress: [.pause, .complete]
        case .paused: [.start, .complete]
        case .completed, .cancelled: [.reopen]
        }
    }

    /// The title as shown for `task`: starting paused work reads "Resume".
    public func title(for task: WorkTask) -> String {
        if self == .start, task.status == .paused { return String(localized: "Resume") }
        return title
    }

    /// Short button title.
    public var title: String {
        switch self {
        case .start: String(localized: "Start")
        case .pause: String(localized: "Pause")
        case .complete: String(localized: "Complete")
        case .reopen: String(localized: "Reopen")
        case .cancel: String(localized: "Cancel task")
        case .moveToTrash: String(localized: "Move to Trash")
        case .restoreFromTrash: String(localized: "Restore")
        case .deletePermanently: String(localized: "Delete Permanently")
        case let .changePriority(priority): priority.title
        case .plan: String(localized: "Plan")
        case .removeFromPlan: String(localized: "Move to Backlog")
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
        case .moveToTrash: "trash"
        case .restoreFromTrash: "arrow.uturn.backward.circle"
        case .deletePermanently: "xmark.bin"
        case .changePriority: "flag"
        case .plan: "calendar.badge.plus"
        case .removeFromPlan: "tray"
        }
    }
}

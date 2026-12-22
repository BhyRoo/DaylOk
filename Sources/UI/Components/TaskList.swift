import SwiftUI
import Domain

/// The one task list used by every screen: rows separated by hairlines,
/// tap to open the detail panel, right-click for `TaskContextMenu`, and an
/// optional per-row trailing control (schedule menu, reorder buttons…).
///
/// Generic over the trailing view instead of taking `AnyView`, so SwiftUI
/// keeps full type information for diffing.
struct TaskList<Trailing: View>: View {
    @Environment(AppModel.self) private var app

    var tasks: [WorkTask]
    var options: TaskListOptions
    private let trailing: (_ task: WorkTask, _ index: Int) -> Trailing

    init(
        _ tasks: [WorkTask],
        options: TaskListOptions = TaskListOptions(),
        @ViewBuilder trailing: @escaping (_ task: WorkTask, _ index: Int) -> Trailing
    ) {
        self.tasks = tasks
        self.options = options
        self.trailing = trailing
    }

    var body: some View {
        let scheduler = TaskScheduler(timeSource: app.environment.timeSource, settings: app.settings)
        VStack(spacing: 0) {
            ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                HStack(spacing: 8) {
                    TaskRow(
                        task: task,
                        health: scheduler.health(of: task),
                        actualMinutes: options.actualMinutes[task.id],
                        isRunning: options.runningTaskIDs.contains(task.id),
                        showsPlannedDay: options.showsPlannedDay,
                        showsCompletion: options.showsCompletionToggle,
                        onToggleComplete: TaskCommand.toggleCompletion(task).map { command in
                            { app.send(command, to: task.id) }
                        },
                        onStartPause: options.showsStartPause
                            ? { app.send(.startOrPause(task), to: task.id) }
                            : nil
                    )
                    trailing(task, index)
                }
                .background(
                    options.highlightsSelection && app.selectedTaskID == task.id
                        ? Color.accentColor.opacity(0.08)
                        : .clear
                )
                .contentShape(Rectangle())
                .onTapGesture { app.selectedTaskID = task.id }
                .contextMenu { TaskContextMenu(task: task) }
                if index < tasks.count - 1 { Divider().opacity(0.4) }
            }
        }
    }
}

extension TaskList where Trailing == EmptyView {
    init(_ tasks: [WorkTask], options: TaskListOptions = TaskListOptions()) {
        self.init(tasks, options: options) { _, _ in EmptyView() }
    }
}

/// What a `TaskList` row shows besides the task itself.
struct TaskListOptions {
    var showsPlannedDay = false
    var showsCompletionToggle = false
    var showsStartPause = false
    var highlightsSelection = false
    var actualMinutes: [TaskID: Int] = [:]
    var runningTaskIDs: Set<TaskID> = []
}

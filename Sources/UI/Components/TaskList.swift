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
                    if let selection = options.selection { SelectionCheckbox(id: task.id, selection: selection) }
                    TaskRow(
                        task: task,
                        health: scheduler.health(of: task),
                        actualMinutes: options.actualMinutes[task.id],
                        isRunning: options.runningTaskIDs.contains(task.id),
                        showsPlannedDay: options.showsPlannedDay,
                        showsCompletion: options.showsCompletionToggle && options.selection == nil,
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
                        ? Theme.accent.opacity(0.08)
                        : .clear
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    if let selection = options.selection {
                        selection.wrappedValue.formSymmetricDifference([task.id])
                    } else {
                        app.selectedTaskID = task.id
                    }
                }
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
    /// While choosing several tasks: a click selects instead of opening.
    var selection: Binding<Set<TaskID>>?
}

struct SelectionCheckbox: View {
    var id: TaskID
    var selection: Binding<Set<TaskID>>

    var body: some View {
        Toggle("Select", isOn: Binding(
            get: { selection.wrappedValue.contains(id) },
            set: { isOn in
                if isOn { selection.wrappedValue.insert(id) } else { selection.wrappedValue.remove(id) }
            }
        ))
        .toggleStyle(.checkbox)
        .labelsHidden()
    }
}

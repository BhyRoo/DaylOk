import SwiftUI
import Domain

/// Right-click actions shared by every task list.
struct TaskContextMenu: View {
    @Environment(AppModel.self) private var app
    var task: WorkTask

    var body: some View {
        if task.status.isOpen {
            item(.startOrPause(task))
            item(.complete)
            Divider()
            Menu("Priority") {
                ForEach(Priority.allCases.reversed(), id: \.self) { priority in
                    Button(priority.title) { app.send(.changePriority(priority), to: task.id) }
                }
            }
            Menu("Move to") {
                Button("Today") { app.send(.plan(on: app.today), to: task.id) }
                Button("Tomorrow") { app.send(.plan(on: app.today.adding(days: 1)), to: task.id) }
                Button("Next week") { app.send(.plan(on: app.today.adding(days: 7)), to: task.id) }
                Divider()
                Button("Inbox") { app.send(.removeFromPlan, to: task.id) }
            }
            Divider()
            item(.cancel(reason: nil))
        } else {
            item(.reopen)
        }
        Divider()
        Button(TaskCommand.delete.title, role: .destructive) { app.send(.delete, to: task.id) }
    }

    private func item(_ command: TaskCommand) -> some View {
        Button(command.title) { app.send(command, to: task.id) }
    }
}

import SwiftUI
import Domain

/// Right-click actions shared by every task list.
struct TaskContextMenu: View {
    @Environment(AppModel.self) private var app
    var task: WorkTask

    var body: some View {
        ForEach(TaskCommand.actions(for: task), id: \.self) { item($0) }
        if task.status.isOpen {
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
                Button("Backlog") { app.send(.removeFromPlan, to: task.id) }
            }
            Divider()
            item(.cancel(reason: nil))
        }
        Divider()
        Button(role: .destructive) {
            app.send(.moveToTrash, to: task.id)
        } label: {
            Label(TaskCommand.moveToTrash.title, systemImage: TaskCommand.moveToTrash.symbolName)
        }
    }

    private func item(_ command: TaskCommand) -> some View {
        Button(command.title(for: task)) { app.send(command, to: task.id) }
    }
}

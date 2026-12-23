import SwiftUI
import Domain
import Services

/// Shown above a list while several tasks are being chosen: select all, the
/// count, and what can be done with the choice.
struct BulkActionBar: View {
    @Environment(AppModel.self) private var app
    /// The tasks on screen; the selection never reaches beyond them.
    var tasks: [WorkTask]
    @Binding var selection: Set<TaskID>
    var isTrash = false
    var onDone: () -> Void
    @ViewState private var isDeleteConfirmationShown = false

    private var chosen: [WorkTask] { tasks.filter { selection.contains($0.id) } }

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { !tasks.isEmpty && chosen.count == tasks.count },
                set: { selection = $0 ? Set(tasks.map(\.id)) : [] }
            )) {
                Text(chosen.isEmpty ? "Select all" : "\(chosen.count) of \(tasks.count) selected").monospacedDigit()
            }
            .toggleStyle(.checkbox)
            .disabled(tasks.isEmpty)
            .keyboardShortcut("a", modifiers: [.command, .shift])
            Spacer()
            Group { if isTrash { trashActions } else { actions } }
                .disabled(chosen.isEmpty)
            Button("Done", action: onDone).keyboardShortcut(.cancelAction)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .confirmationDialog("Delete \(formatTaskCount(chosen.count)) permanently?", isPresented: $isDeleteConfirmationShown) {
            Button("Delete Permanently", role: .destructive) { run(.deletePermanently) }
        } message: {
            Text("Their notes, work sessions and attachments are deleted too. This can't be undone.")
        }
    }

    @ViewBuilder
    private var actions: some View {
        Menu("Schedule") {
            item("Today", .plan(on: app.today))
            item("Tomorrow", .plan(on: app.today.adding(days: 1)))
            item("Next week", .plan(on: app.today.adding(days: 7)))
            Divider()
            item("Move to Backlog", .moveToBacklog)
        }
        .fixedSize()
        Menu("Edit") {
            Menu("Priority") {
                ForEach(Priority.allCases.reversed(), id: \.self) { item($0.title, .changePriority($0)) }
            }
            Menu("Category") {
                ForEach(app.categories) { item($0.name, .changeCategory($0.id)) }
                Divider()
                item("No category", .changeCategory(nil))
            }
            Divider()
            item("Complete", .complete)
            item("Reopen", .reopen)
        }
        .fixedSize()
        Button(role: .destructive) {
            run(.moveToTrash)
        } label: {
            Label("Delete", systemImage: "trash")
        }
        .help("Move the selected tasks to the Trash")
    }

    @ViewBuilder
    private var trashActions: some View {
        Button("Restore") { run(.restoreFromTrash) }
        Button("Delete Permanently…", role: .destructive) { isDeleteConfirmationShown = true }
    }

    /// Offered only when it fits at least one chosen task, and says how many.
    private func item(_ title: String, _ action: BulkAction) -> some View {
        let count = chosen.count(where: action.applies)
        return Button(count == chosen.count ? title : "\(title) (\(count))") { run(action) }
            .disabled(count == 0)
    }

    private func run(_ action: BulkAction) {
        let ids = Set(chosen.map(\.id))
        Task {
            await app.run(action, on: ids)
            selection = []
        }
    }
}

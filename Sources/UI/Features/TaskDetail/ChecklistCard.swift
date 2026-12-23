import SwiftUI
import Domain
import Services

/// The steps of a task: add (or paste a list), tick, rename, drag to reorder.
struct ChecklistCard: View {
    @Environment(AppModel.self) private var app
    var taskID: TaskID
    var items: [ChecklistItem]
    @ViewState private var draft = ""
    @ViewState private var editing: ChecklistItemID?
    @ViewState private var editingTitle = ""
    @FocusState private var isAdding: Bool
    @FocusState private var isRenaming: Bool

    var body: some View {
        Card(
            "Checklist",
            subtitle: items.isEmpty ? nil : "\(items.count(where: \.isDone)) of \(items.count) done",
            systemImage: "checklist"
        ) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { item in row(item) }
                HStack(spacing: 8) {
                    Image(systemName: "plus").foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
                    TextField("Add a step", text: $draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .focused($isAdding)
                        .onSubmit(add)
                    if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Add", action: add).controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func row(_ item: ChecklistItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button {
                run { try await $0.setDone(!item.isDone, item: item) }
            } label: {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(item.isDone ? Theme.success : .secondary)
            }
            .buttonStyle(.plain)
            .frame(width: 16)
            .accessibilityLabel(item.isDone ? "Mark “\(item.title)” as not done" : "Mark “\(item.title)” as done")

            if editing == item.id {
                TextField("Step", text: $editingTitle)
                    .textFieldStyle(.plain)
                    .focused($isRenaming)
                    .onSubmit { commitRename(item) }
                    .onChange(of: isRenaming) { _, focused in if !focused { commitRename(item) } }
            } else {
                Text(item.title)
                    .strikethrough(item.isDone)
                    .foregroundStyle(item.isDone ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        editingTitle = item.title
                        editing = item.id
                        isRenaming = true
                    }
            }
            Button {
                run { try await $0.delete(item) }
            } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .help("Delete this step")
            .accessibilityLabel("Delete “\(item.title)”")
        }
        .padding(.vertical, 2)
        .draggable("kynora-step:" + item.id.rawValue)
        .dropDestination(for: String.self) { dropped, _ in
            guard let raw = dropped.first, raw.hasPrefix("kynora-step:") else { return false }
            let id = ChecklistItemID(rawValue: String(raw.dropFirst("kynora-step:".count)))
            guard items.contains(where: { $0.id == id }) else { return false }
            let taskID = taskID
            run { try await $0.move(id, to: item.id, in: taskID) }
            return true
        }
        .contextMenu {
            if let index = items.firstIndex(of: item) {
                Button("Move Up") { move(item, to: index - 1) }.disabled(index == 0)
                Button("Move Down") { move(item, to: index + 1) }.disabled(index == items.count - 1)
                Divider()
            }
            Button("Delete", role: .destructive) { run { try await $0.delete(item) } }
        }
    }

    private func move(_ item: ChecklistItem, to index: Int) {
        guard items.indices.contains(index) else { return }
        let target = items[index].id, taskID = taskID
        run { try await $0.move(item.id, to: target, in: taskID) }
    }

    private func add() {
        let text = draft, taskID = taskID
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft = ""
        isAdding = true
        run { try await $0.add(text, to: taskID) }
    }

    private func commitRename(_ item: ChecklistItem) {
        guard editing == item.id else { return }
        editing = nil
        let title = editingTitle
        guard title != item.title else { return }
        run { try await $0.rename(item, to: title) }
    }

    private func run(_ operation: @escaping @Sendable (ChecklistService) async throws -> Void) {
        let service = app.environment.checklists
        Task { await app.perform { try await operation(service) } }
    }
}

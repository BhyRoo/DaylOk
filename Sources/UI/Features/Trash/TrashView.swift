import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class TrashModel {
    var tasks: [WorkTask] = []
    var isLoading = true

    func load(_ app: AppModel) async {
        do {
            let found = try await app.environment.tasks.trashedTasks()
            try Task.checkCancellation()
            tasks = found
        } catch is CancellationError {
            // A newer load replaced this one.
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

/// Deleted tasks, kept for `TrashPolicy.retentionDays` so a delete is never
/// a loss: restore one, delete one for good, or empty the whole Trash.
struct TrashView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model: TrashModel
    @ViewState private var isEmptyConfirmationShown = false
    /// `nil` outside selection mode.
    @ViewState private var selection: Set<TaskID>?
    @ViewState private var pendingPermanentDelete: WorkTask?

    init(model: TrashModel = TrashModel()) {
        _model = ViewState(wrappedValue: model)
    }

    var body: some View {
        PageScaffold(
            title: "Backlog",
            subtitle: String(localized: "Deleted tasks stay in the Trash for \(TrashPolicy.default.retentionDays) days, then are removed for good."),
            toolbar: {
                Button("Select", systemImage: "checklist") { selection = [] }
                    .disabled(model.tasks.isEmpty || selection != nil)
                Button(role: .destructive) {
                    isEmptyConfirmationShown = true
                } label: {
                    Label("Empty Trash", systemImage: "trash.slash")
                }
                .disabled(model.tasks.isEmpty)
            }
        ) {
            BacklogTabs()
            if selection != nil {
                BulkActionBar(tasks: model.tasks, selection: selected, isTrash: true) { selection = nil }
            }
            Card {
                if model.tasks.isEmpty {
                    EmptyStateView(
                        systemImage: "trash",
                        title: model.isLoading ? "Loading…" : "Trash is empty",
                        message: "Tasks you delete wait here, so nothing is lost by accident."
                    )
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(model.tasks.enumerated()), id: \.element.id) { index, task in
                            if index > 0 { Divider() }
                            row(task)
                        }
                    }
                }
            }
        }
        .task(id: app.dataVersion) { await model.load(app) }
        .confirmationDialog(
            "Delete \(formatTaskCount(model.tasks.count)) permanently?",
            isPresented: $isEmptyConfirmationShown
        ) {
            Button("Empty Trash", role: .destructive) {
                Task { await app.perform { _ = try await app.environment.tasks.emptyTrash() } }
            }
        } message: {
            Text("Their notes, work sessions and attachments are deleted too. This can't be undone.")
        }
        .confirmationDialog(
            "Delete “\(pendingPermanentDelete?.title ?? "")” permanently?",
            isPresented: Binding(
                get: { pendingPermanentDelete != nil },
                set: { if !$0 { pendingPermanentDelete = nil } }
            ),
            presenting: pendingPermanentDelete
        ) { task in
            Button("Delete Permanently", role: .destructive) { app.send(.deletePermanently, to: task.id) }
        } message: { _ in
            Text("Its notes, work sessions and attachments are deleted too. This can't be undone.")
        }
    }

    private var selected: Binding<Set<TaskID>> {
        Binding(get: { selection ?? [] }, set: { selection = $0 })
    }

    private func row(_ task: WorkTask) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if selection != nil { SelectionCheckbox(id: task.id, selection: selected) }
            Image(systemName: task.status.symbolName)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    CategoryChip(category: app.category(task.categoryID), fallbackName: task.categoryNameSnapshot)
                    Text(detail(for: task))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 12)
            Button {
                app.send(.restoreFromTrash, to: task.id)
            } label: {
                Label(TaskCommand.restoreFromTrash.title, systemImage: TaskCommand.restoreFromTrash.symbolName)
            }
            .buttonStyle(.bordered)
            Button(role: .destructive) {
                pendingPermanentDelete = task
            } label: {
                Image(systemName: TaskCommand.deletePermanently.symbolName)
            }
            .buttonStyle(.borderless)
            .help(TaskCommand.deletePermanently.title)
            .accessibilityLabel(TaskCommand.deletePermanently.title)
        }
        .padding(.vertical, 10)
        .contextMenu {
            Button(TaskCommand.restoreFromTrash.title) { app.send(.restoreFromTrash, to: task.id) }
            Divider()
            Button(TaskCommand.deletePermanently.title, role: .destructive) { pendingPermanentDelete = task }
        }
    }

    /// "Deleted 3 days ago · removed in 27 days"
    private func detail(for task: WorkTask) -> String {
        guard let deletedAt = task.deletedAt else { return task.status.title }
        let now = app.environment.timeSource.now
        let deleted = deletedAt.formatted(.relative(presentation: .named))
        guard let expiry = app.environment.tasks.trashExpiry(for: task) else {
            return String(localized: "Deleted \(deleted)")
        }
        // Whole days still to go, rounded up: deleted 3 days ago → 27 left.
        let days = max(0, Int((expiry.timeIntervalSince(now) / 86_400).rounded(.up)))
        let remaining = days == 0
            ? String(localized: "removed today")
            : String(AttributedString(localized: "removed in ^[\(days) day](inflect: true)").characters)
        return String(localized: "Deleted \(deleted) · \(remaining)")
    }
}

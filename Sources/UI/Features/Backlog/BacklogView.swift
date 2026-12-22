import SwiftUI
import Domain

@MainActor
@Observable
final class TaskListModel {
    var tasks: [WorkTask] = []
    var searchText = ""
    var selectedCategories: Set<CategoryID> = []
    var selectedPriorities: Set<Priority> = []
    var isLoading = true

    /// Everything a reload depends on. One `.task(id:)` keyed on this
    /// replaces four separate tasks that could finish out of order and leave
    /// an older result on screen.
    struct LoadKey: Hashable {
        var dataVersion: Int
        var searchText: String
        var categories: Set<CategoryID>
        var priorities: Set<Priority>
    }

    func loadKey(_ app: AppModel) -> LoadKey {
        LoadKey(
            dataVersion: app.dataVersion,
            searchText: searchText,
            categories: selectedCategories,
            priorities: selectedPriorities
        )
    }

    /// Reloads after a short pause, so typing a search does not fire a
    /// query per keystroke. A newer key cancels this load; a cancelled load
    /// never writes its (stale) result.
    func reload(_ app: AppModel, debounce: Duration = .milliseconds(200)) async {
        do {
            if !isLoading { try await Task.sleep(for: debounce) }
            let found = try await app.environment.queries.backlog(
                searchText: searchText,
                categoryIDs: selectedCategories,
                priorities: selectedPriorities
            )
            try Task.checkCancellation()
            tasks = found
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

/// Unscheduled capture. Everything lands here first unless it was given a day.
struct BacklogView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model: TaskListModel

    init(model: TaskListModel = TaskListModel()) {
        _model = ViewState(wrappedValue: model)
    }

    var body: some View {
        @Bindable var model = model

        PageScaffold(
            title: "Backlog",
            subtitle: String(AttributedString(localized: "^[\(model.tasks.count) unscheduled task](inflect: true)").characters),
            toolbar: {
                Button { app.openQuickAdd() } label: { Label("Quick Add", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
            }
        ) {
            BacklogTabs()
            FilterBar(model: model)

            Card {
                if model.tasks.isEmpty {
                    EmptyStateView(
                        systemImage: "tray",
                        title: model.isLoading ? "Loading…" : "Backlog is clear",
                        message: "Capture anything that comes up with ⌘N — sort it into a day later.",
                        actionTitle: "Capture a task",
                        action: { app.openQuickAdd() }
                    )
                } else {
                    TaskList(model.tasks, options: TaskListOptions(showsCompletionToggle: true)) { task, _ in
                        Menu {
                            Button("Today") { app.send(.plan(on: app.today), to: task.id) }
                            Button("Tomorrow") { app.send(.plan(on: app.today.adding(days: 1)), to: task.id) }
                            Button("Next week") { app.send(.plan(on: app.today.adding(days: 7)), to: task.id) }
                        } label: {
                            Label("Schedule", systemImage: "calendar.badge.plus")
                                .labelStyle(.iconOnly)
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 28)
                        .help("Schedule")
                    }
                }
            }
        }
        .taskDetailPanel()
        .task(id: model.loadKey(app)) { await model.reload(app) }
    }
}

/// Search plus category and priority filters, shared by the list screens.
struct FilterBar: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: TaskListModel

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
                TextField("Search tasks and notes", text: $model.searchText)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: 320)

            Menu {
                ForEach(app.categories) { category in
                    Toggle(category.name, isOn: Binding(
                        get: { model.selectedCategories.contains(category.id) },
                        set: { isOn in
                            if isOn { model.selectedCategories.insert(category.id) }
                            else { model.selectedCategories.remove(category.id) }
                        }
                    ))
                }
                if !model.selectedCategories.isEmpty {
                    Divider()
                    Button("Clear") { model.selectedCategories.removeAll() }
                }
            } label: {
                Label(
                    model.selectedCategories.isEmpty ? "Category" : "\(model.selectedCategories.count) categories",
                    systemImage: "folder"
                )
            }
            .frame(width: 160)

            Menu {
                ForEach(Priority.allCases.reversed(), id: \.self) { priority in
                    Toggle(priority.title, isOn: Binding(
                        get: { model.selectedPriorities.contains(priority) },
                        set: { isOn in
                            if isOn { model.selectedPriorities.insert(priority) }
                            else { model.selectedPriorities.remove(priority) }
                        }
                    ))
                }
                if !model.selectedPriorities.isEmpty {
                    Divider()
                    Button("Clear") { model.selectedPriorities.removeAll() }
                }
            } label: {
                Label(
                    model.selectedPriorities.isEmpty ? "Priority" : "\(model.selectedPriorities.count) priorities",
                    systemImage: "flag"
                )
            }
            .frame(width: 150)

            Spacer()
        }
    }
}

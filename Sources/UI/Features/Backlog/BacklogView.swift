import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class TaskListModel {
    var tasks: [WorkTask] = []
    /// The tab `tasks` belongs to, so a tab never shows another one's rows.
    var loadedScope: TaskListScope?
    var searchText = ""
    var selectedCategories: Set<CategoryID> = []
    var selectedPriorities: Set<Priority> = []

    /// Everything a reload depends on. One `.task(id:)` keyed on this
    /// replaces four separate tasks that could finish out of order and leave
    /// an older result on screen.
    struct LoadKey: Hashable {
        var scope: TaskListScope
        var dataVersion: Int
        var searchText: String
        var categories: Set<CategoryID>
        var priorities: Set<Priority>
    }

    func loadKey(_ app: AppModel) -> LoadKey {
        LoadKey(
            scope: app.router.backlogScope,
            dataVersion: app.dataVersion,
            searchText: searchText,
            categories: selectedCategories,
            priorities: selectedPriorities
        )
    }

    var isFiltering: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
            || !selectedCategories.isEmpty || !selectedPriorities.isEmpty
    }

    /// Reloads after a short pause, so typing a search does not fire a
    /// query per keystroke. A newer key cancels this load; a cancelled load
    /// never writes its (stale) result.
    func reload(_ app: AppModel, debounce: Duration = .milliseconds(200)) async {
        do {
            let scope = app.router.backlogScope
            // Switching tabs is a click, not typing: answer it at once.
            if loadedScope == scope { try await Task.sleep(for: debounce) }
            let found = try await app.environment.queries.list(
                scope,
                searchText: searchText,
                categoryIDs: selectedCategories,
                priorities: selectedPriorities
            )
            try Task.checkCancellation()
            tasks = found
            loadedScope = scope
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
    }
}

/// Every task in one place, by tab: unscheduled capture first (where a task
/// lands unless it was given a day), then scheduled and finished work — the
/// same tasks Upcoming shows on its calendar.
struct BacklogView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model: TaskListModel
    /// `nil` outside selection mode.
    @ViewState private var selection: Set<TaskID>?

    init(model: TaskListModel = TaskListModel(), selection: Set<TaskID>? = nil) {
        _model = ViewState(wrappedValue: model)
        _selection = ViewState(wrappedValue: selection)
    }

    var body: some View {
        @Bindable var model = model

        PageScaffold(
            title: "Backlog",
            subtitle: subtitle,
            toolbar: {
                Button("Select", systemImage: "checklist") {
                    app.selectedTaskID = nil
                    selection = []
                }
                .disabled(tasks.isEmpty || selection != nil)
                Button { app.openQuickAdd() } label: { Label("Quick Add", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
            }
        ) {
            BacklogTabs()
            FilterBar(model: model)
            if let selected {
                BulkActionBar(tasks: tasks, selection: selected) { selection = nil }
            }

            Card {
                if tasks.isEmpty {
                    emptyState
                } else if scope == .backlog {
                    TaskList(tasks, options: TaskListOptions(showsCompletionToggle: true, selection: selected)) { task, _ in
                        if selection == nil { ScheduleMenu(task: task) }
                    }
                } else {
                    TaskDayList(tasks: tasks, newestFirst: scope != .scheduled, selection: selected)
                        .id(scope)
                }
            }
        }
        .taskDetailPanel()
        .task(id: model.loadKey(app)) { await model.reload(app) }
        .onChange(of: scope) { selection = nil }
    }

    private var scope: TaskListScope { app.router.backlogScope }
    private var selected: Binding<Set<TaskID>>? {
        selection == nil ? nil : Binding(get: { selection ?? [] }, set: { selection = $0 })
    }
    private var tasks: [WorkTask] { model.loadedScope == scope ? model.tasks : [] }

    private var subtitle: String {
        let count = tasks.count
        let text: AttributedString = switch scope {
        case .backlog: AttributedString(localized: "^[\(count) unscheduled task](inflect: true)")
        case .scheduled: AttributedString(localized: "^[\(count) scheduled task](inflect: true)")
        case .done: AttributedString(localized: "^[\(count) finished task](inflect: true)")
        case .all: AttributedString(localized: "^[\(count) task](inflect: true) in total")
        }
        return String(text.characters)
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.loadedScope != scope {
            EmptyStateView(systemImage: "tray", title: "Loading…", message: "")
        } else if model.isFiltering {
            EmptyStateView(
                systemImage: "magnifyingglass",
                title: "No matching tasks",
                message: "Try another search or clear the filters."
            )
        } else {
            switch scope {
            case .backlog, .all:
                EmptyStateView(
                    systemImage: "tray",
                    title: scope == .all ? "No tasks yet" : "Backlog is clear",
                    message: "Capture anything that comes up with ⌘N — sort it into a day later.",
                    actionTitle: "Capture a task",
                    action: { app.openQuickAdd() }
                )
            case .scheduled:
                EmptyStateView(
                    systemImage: "calendar",
                    title: "Nothing scheduled",
                    message: "Tasks with a day appear here and in Upcoming."
                )
            case .done:
                EmptyStateView(
                    systemImage: "checkmark.circle",
                    title: "Nothing finished yet",
                    message: "Tasks you complete appear here and stay in Upcoming."
                )
            }
        }
    }
}

/// Puts an undated task on a day.
private struct ScheduleMenu: View {
    @Environment(AppModel.self) private var app
    var task: WorkTask

    var body: some View {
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

/// Tasks under the day they are planned on, the same day Upcoming shows them.
private struct TaskDayList: View {
    @Environment(AppModel.self) private var app
    var tasks: [WorkTask]
    var newestFirst: Bool
    var selection: Binding<Set<TaskID>>?
    /// Finished work only grows; a long list is drawn a page at a time.
    @ViewState private var limit = pageSize
    private static let pageSize = 200

    var body: some View {
        let groups = TaskDayGroup.groups(of: tasks, newestFirst: newestFirst)
        VStack(alignment: .leading, spacing: 14) {
            ForEach(visible(groups)) { group in
                VStack(alignment: .leading, spacing: 4) {
                    Text(title(group.day))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    TaskList(group.tasks, options: TaskListOptions(showsCompletionToggle: true, selection: selection))
                }
            }
            if tasks.count > limit {
                Button("Show more") { limit += Self.pageSize }
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func visible(_ groups: [TaskDayGroup]) -> [TaskDayGroup] {
        var room = limit
        return groups.compactMap { group in
            guard room > 0 else { return nil }
            var shown = group
            shown.tasks = Array(group.tasks.prefix(room))
            room -= shown.tasks.count
            return shown
        }
    }

    private func title(_ day: EpochDay?) -> String {
        guard let day else { return String(localized: "No date") }
        let date = app.formattedDate(day, style: .full)
        return day == app.today ? String(localized: "Today · \(date)") : date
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

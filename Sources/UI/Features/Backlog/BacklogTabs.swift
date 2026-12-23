import SwiftUI
import Domain

/// The tabs of the Backlog page: the Backlog itself, scheduled work, finished
/// work, everything, and the Trash. Trash is its own destination, so ⌘7 and
/// "show in Trash" still land on it; the sidebar only lists Backlog.
struct BacklogTabs: View {
    @Environment(AppModel.self) private var app
    @Environment(SidebarCounts.self) private var counts

    private enum Tab: Hashable {
        case tasks(TaskListScope)
        case trash
    }

    var body: some View {
        Picker("Show", selection: Binding(
            get: { app.destination == .trash ? Tab.trash : .tasks(app.router.backlogScope) },
            set: { tab in
                switch tab {
                case let .tasks(scope):
                    app.router.backlogScope = scope
                    app.destination = .backlog
                case .trash:
                    app.destination = .trash
                }
            }
        )) {
            ForEach(TaskListScope.allCases, id: \.self) { scope in
                Text(title(scope.title, count: counts.count(for: scope))).tag(Tab.tasks(scope))
            }
            Text(title("Trash", count: counts.trash)).tag(Tab.trash)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private func title(_ name: String, count: Int) -> String {
        count > 0 ? "\(name) (\(count))" : name
    }
}

extension TaskListScope {
    var title: String {
        switch self {
        case .backlog: String(localized: "Backlog")
        case .scheduled: String(localized: "Scheduled")
        case .done: String(localized: "Done")
        case .all: String(localized: "All")
        }
    }
}

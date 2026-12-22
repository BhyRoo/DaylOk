import SwiftUI

/// Backlog and Trash as two tabs of one page. Each tab is its own
/// destination (`.backlog`, `.trash`), so ⌘2 / ⌘7 and "show in Trash" still
/// land on the right one; the sidebar only lists Backlog.
struct BacklogTabs: View {
    @Environment(AppModel.self) private var app
    @Environment(SidebarCounts.self) private var counts

    var body: some View {
        Picker("Show", selection: Binding(
            get: { app.destination == .trash ? Destination.trash : .backlog },
            set: { app.destination = $0 }
        )) {
            Label(title("Backlog", count: counts.backlog), systemImage: Destination.backlog.symbolName)
                .tag(Destination.backlog)
            Label(title("Trash", count: counts.trash), systemImage: Destination.trash.symbolName)
                .tag(Destination.trash)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private func title(_ name: String, count: Int) -> String {
        count > 0 ? "\(name) (\(count))" : name
    }
}

import SwiftUI
import Domain
import Services

/// ⌘K: find a task or a work note from any page and open it.
struct SearchPalette: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @ViewState private var text: String
    @ViewState private var results = SearchResults()
    @ViewState private var selected = 0
    @FocusState private var isFocused: Bool

    init(text: String = "") { _text = ViewState(wrappedValue: text) }

    private var hits: [(task: WorkTask, note: Note?)] {
        results.tasks.map { ($0, nil) } + results.notes.map { ($0.task, $0.note) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search tasks and notes", text: $text)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($isFocused)
                    .onSubmit { open(selected) }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).controlSize(.small)
            }
            .padding(14)
            Divider()
            if hits.isEmpty {
                Text(text.trimmingCharacters(in: .whitespaces).isEmpty ? "Type to search every task and work note." : "Nothing found.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(hits.enumerated()), id: \.offset) { index, hit in
                                if index == 0, hit.note == nil { SectionLabel(text: "Tasks").padding(.horizontal, 8) }
                                if index == results.tasks.count { SectionLabel(text: "Notes").padding(.horizontal, 8).padding(.top, 8) }
                                row(hit.task, note: hit.note, isSelected: index == selected)
                                    .id(index)
                                    .onTapGesture { open(index) }
                                    .accessibilityAddTraits(.isButton)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: selected) { proxy.scrollTo(selected) }
                }
            }
        }
        .frame(width: 580, height: 400)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { isFocused = true }
        .task(id: text) {
            do {
                try await Task.sleep(for: .milliseconds(120))
                let found = try await app.environment.search(text)
                try Task.checkCancellation()
                results = found
                selected = 0
            } catch is CancellationError {
                return
            } catch {
                app.present(error)
            }
        }
    }

    private func row(_ task: WorkTask, note: Note?, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: note == nil ? task.status.symbolName : "note.text")
                .foregroundStyle(task.status.isOpen ? Theme.accent : .secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(note?.body ?? task.title).lineLimit(1)
                Text(note == nil ? place(task) : task.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(isSelected ? Theme.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    private func place(_ task: WorkTask) -> String {
        let day = task.plannedDay.map(app.dayLabel) ?? String(localized: "Backlog")
        return "\(task.status.title) · \(day)"
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        guard !hits.isEmpty else { return .ignored }
        selected = min(max(0, selected + offset), hits.count - 1)
        return .handled
    }

    private func open(_ index: Int) {
        guard hits.indices.contains(index) else { return }
        let task = hits[index].task
        dismiss()
        app.show(task)
    }
}

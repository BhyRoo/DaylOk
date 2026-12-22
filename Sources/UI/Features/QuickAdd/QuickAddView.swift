import SwiftUI
import Domain
import Services

/// Capture in seconds: type one line, press Return.
///
/// Everything else on this sheet is a *suggestion* the user can override —
/// nothing is required beyond the title.
@MainActor
@Observable
final class QuickAddModel {
    var input = ""
    var suggestion: TaskSuggestion?
    var isAdvancedShown = false
    var isSaving = false

    // Overrides, applied on top of the suggestion.
    var priorityOverride: Priority?
    var categoryOverride: CategoryID?
    var estimateOverride: Int?
    var plannedDayOverride: EpochDay?
    var notes = ""

    private var pendingTask: Task<Void, Never>?

    func refreshSuggestion(_ app: AppModel) {
        pendingTask?.cancel()
        let text = input
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            suggestion = nil
            return
        }
        pendingTask = Task { [weak self] in
            // Debounced: the engine reads history, so it should not run on
            // every keystroke.
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            do {
                let recommendations = try await app.environment.recurring.recommendations()
                let result = try await app.environment.tasks.suggestion(for: text, recommendations: recommendations)
                guard !Task.isCancelled else { return }
                self?.suggestion = result
            } catch {
                app.present(error)
            }
        }
    }

    var resolved: TaskSuggestion? {
        guard var suggestion else { return nil }
        if let priorityOverride { suggestion.priority = priorityOverride }
        if let categoryOverride { suggestion.categoryID = categoryOverride }
        if let estimateOverride { suggestion.estimateMinutes = estimateOverride }
        if let plannedDayOverride { suggestion.plannedDay = plannedDayOverride }
        return suggestion
    }

    func save(_ app: AppModel) async -> Bool {
        guard let resolved else { return false }
        isSaving = true
        defer { isSaving = false }
        let notes = notes
        return await app.perform {
            let created = try await app.environment.tasks.create(from: resolved)
            if !notes.trimmingCharacters(in: .whitespaces).isEmpty {
                _ = try await app.environment.tasks.edit(created.id, TaskPatch(details: notes))
            }
        }
    }

    func reset() {
        input = ""
        suggestion = nil
        priorityOverride = nil
        categoryOverride = nil
        estimateOverride = nil
        plannedDayOverride = nil
        notes = ""
        isAdvancedShown = false
    }
}

struct QuickAddView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @ViewState private var model = QuickAddModel()
    @FocusState private var isInputFocused: Bool

    var body: some View {
        @Bindable var model = model

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill").foregroundStyle(.tint)
                    .accessibilityHidden(true)
                TextField("What needs doing?", text: $model.input)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .focused($isInputFocused)
                    .onSubmit { Task { await submit() } }
                    .onChange(of: model.input) { model.refreshSuggestion(app) }
            }
            .padding(12)
            .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 10))

            if let suggestion = model.resolved {
                suggestionSummary(suggestion)
            } else {
                Text("Try “Check replication status tomorrow at 09:00 ~15m !high”. Type plainly — the rest is inferred from your history.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.isAdvancedShown, model.resolved != nil {
                advancedFields
            }

            HStack {
                Button(model.isAdvancedShown ? "Hide details" : "Add details") {
                    model.isAdvancedShown.toggle()
                }
                .buttonStyle(.link)
                .disabled(model.resolved == nil)

                Spacer()

                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add Task") { Task { await submit() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.resolved == nil || model.isSaving)
            }
        }
        .padding(18)
        .frame(width: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { isInputFocused = true }
    }

    private func suggestionSummary(_ suggestion: TaskSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                PriorityBadge(priority: suggestion.priority)
                CategoryChip(category: app.category(suggestion.categoryID))
                chip("timer", formatMinutes(suggestion.estimateMinutes))
                if let day = suggestion.plannedDay {
                    chip("calendar", app.dayLabel(day))
                } else {
                    chip("tray", "Inbox")
                }
                if let start = suggestion.startMinutes {
                    chip("clock", app.formattedMinutesOfDay(start))
                }
                if let recurrence = suggestion.recurrence {
                    chip("repeat", recurrence.title)
                }
            }

            if !suggestion.rationale.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(suggestion.rationale, id: \.self) { reason in
                        HStack(alignment: .top, spacing: 4) {
                            Image(systemName: "sparkles").font(.system(size: 8)).foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            Text(reason).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
    }

    @ViewBuilder
    private var advancedFields: some View {
        @Bindable var model = model

        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                Text("Priority").font(.caption).foregroundStyle(.secondary)
                Picker("Priority", selection: Binding(
                    get: { model.resolved?.priority ?? .medium },
                    set: { model.priorityOverride = $0 }
                )) {
                    ForEach(Priority.allCases.reversed(), id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: 140)

                Text("Category").font(.caption).foregroundStyle(.secondary)
                Picker("Category", selection: Binding(
                    get: { model.resolved?.categoryID },
                    set: { model.categoryOverride = $0 }
                )) {
                    Text("None").tag(CategoryID?.none)
                    ForEach(app.categories) { Text($0.name).tag(CategoryID?.some($0.id)) }
                }
                .labelsHidden()
                .frame(width: 170)
            }
            GridRow {
                Text("Estimate").font(.caption).foregroundStyle(.secondary)
                Picker("Estimate", selection: Binding(
                    get: { model.resolved?.estimateMinutes ?? 30 },
                    set: { model.estimateOverride = $0 }
                )) {
                    ForEach([5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240], id: \.self) {
                        Text(formatMinutes($0)).tag($0)
                    }
                }
                .labelsHidden()
                .frame(width: 140)

                Text("Plan for").font(.caption).foregroundStyle(.secondary)
                Picker("Plan for", selection: Binding(
                    get: { model.resolved?.plannedDay },
                    set: { model.plannedDayOverride = $0 }
                )) {
                    Text("Inbox").tag(EpochDay?.none)
                    Text("Today").tag(EpochDay?.some(app.today))
                    Text("Tomorrow").tag(EpochDay?.some(app.today.adding(days: 1)))
                    Text("Next week").tag(EpochDay?.some(app.today.adding(days: 7)))
                }
                .labelsHidden()
                .frame(width: 170)
            }
        }

        VStack(alignment: .leading, spacing: 4) {
            Text("Notes").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $model.notes)
                .font(.callout)
                .frame(height: 60)
                .padding(4)
                .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func chip(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 9)).accessibilityHidden(true)
            Text(text).font(.caption2)
        }
        .accessibilityElement(children: .combine)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Theme.subtleBackground, in: Capsule())
    }

    private func submit() async {
        guard model.resolved != nil else { return }
        if await model.save(app) {
            model.reset()
            dismiss()
        }
    }
}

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
    /// Details start open: priority, estimate, deadline and notes are part of
    /// adding a task, not an afterthought.
    var isAdvancedShown = true
    var isSaving = false

    // Overrides, applied on top of the suggestion.
    var priorityOverride: Priority?
    var categoryOverride: CategoryID?
    var estimateOverride: Int?
    /// `nil` = keep what the text says; `.some(nil)` = Backlog (no day).
    var plannedDayOverride: EpochDay??
    /// `nil` = keep what the text says; `.some(nil)` = no deadline.
    var dueOverride: Date??
    var notes = ""
    var projectID: ProjectID?
    var projects: [Project] = []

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
        if let plannedDayOverride {
            suggestion.plannedDay = plannedDayOverride
            // A start time only means something on a day.
            if plannedDayOverride == nil { suggestion.startMinutes = nil }
        }
        if let dueOverride { suggestion.dueDate = dueOverride }
        return suggestion
    }

    func save(_ app: AppModel) async -> Bool {
        guard let resolved else { return false }
        isSaving = true
        defer { isSaving = false }
        let notes = notes.trimmingCharacters(in: .whitespaces).isEmpty ? nil : notes
        let projectID = projectID
        return await app.perform {
            let created = try await app.environment.tasks.create(from: resolved)
            if notes != nil || projectID != nil {
                _ = try await app.environment.tasks.edit(
                    created.id, TaskPatch(details: notes, projectID: projectID.map { .some($0) })
                )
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
        dueOverride = nil
        notes = ""
        projectID = nil
        isAdvancedShown = true
    }
}

struct QuickAddView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @ViewState private var model = QuickAddModel()
    @FocusState private var isInputFocused: Bool
    /// Set when shown in its own window instead of a sheet.
    var onClose: (() -> Void)?

    init(onClose: (() -> Void)? = nil) { self.onClose = onClose }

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

            dateRow

            if let suggestion = model.resolved {
                suggestionSummary(suggestion)
            } else {
                Text("Try “Check replication status tomorrow at 09:00 ~15m !high”. Type plainly — the rest is inferred from your history.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.isAdvancedShown {
                advancedFields
            }

            HStack {
                Button(model.isAdvancedShown ? "Hide details" : "Add details") {
                    model.isAdvancedShown.toggle()
                }
                .buttonStyle(.link)

                Spacer()

                Button("Cancel", role: .cancel) { close() }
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
        .task { model.projects = (try? await app.environment.projects.all()) ?? [] }
        .onAppear {
            isInputFocused = true
            if let day = app.router.quickAddDay {
                model.plannedDayOverride = .some(day)
                app.router.quickAddDay = nil
            }
        }
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    // MARK: - Date

    /// The day the task is for, always in view: Backlog (no day yet), Today,
    /// Tomorrow, or any date. Typing "tomorrow" or "friday" sets it too; a
    /// choice made here wins over the text.
    private var dateRow: some View {
        let day = selectedDay
        return HStack(spacing: 10) {
            Label("Date", systemImage: "calendar")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
            Picker("Date", selection: Binding(
                get: { preset(for: day) },
                set: { choose($0) }
            )) {
                Text("Backlog").tag(DatePreset.backlog)
                Text("Today").tag(DatePreset.today)
                Text("Tomorrow").tag(DatePreset.tomorrow)
                Text("Other date").tag(DatePreset.other)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if let day {
                DatePicker(
                    "Day",
                    selection: Binding(
                        get: { app.calendar.date(from: day) },
                        set: { model.plannedDayOverride = .some(app.calendar.epochDay(for: $0)) }
                    ),
                    in: app.calendar.date(from: app.today)...,
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.field)
                .fixedSize()
            }
            Spacer(minLength: 0)
        }
    }

    private enum DatePreset: Hashable { case backlog, today, tomorrow, other }

    /// The day in effect: the user's choice, else what the text implies.
    /// The deadline shown in details: a picked one wins, even before the text
    /// has been parsed into a suggestion.
    private var deadline: Date? {
        if let override = model.dueOverride { return override }
        return model.resolved?.dueDate
    }

    private var selectedDay: EpochDay? {
        if let override = model.plannedDayOverride { return override }
        return model.suggestion?.plannedDay
    }

    private func preset(for day: EpochDay?) -> DatePreset {
        switch day {
        case nil: .backlog
        case app.today: .today
        case app.today.adding(days: 1): .tomorrow
        default: .other
        }
    }

    private func choose(_ preset: DatePreset) {
        switch preset {
        case .backlog: model.plannedDayOverride = .some(nil)
        case .today: model.plannedDayOverride = .some(app.today)
        case .tomorrow: model.plannedDayOverride = .some(app.today.adding(days: 1))
        case .other:
            // Start the picker two days out; the date field is right there to change it.
            let current = selectedDay
            let start = current.map { $0 > app.today.adding(days: 1) ? $0 : app.today.adding(days: 2) } ?? app.today.adding(days: 2)
            model.plannedDayOverride = .some(start)
        }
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
                    chip("tray", "Backlog")
                }
                if let start = suggestion.startMinutes {
                    chip("clock", app.formattedMinutesOfDay(start))
                }
                if let recurrence = suggestion.recurrence {
                    chip("repeat", recurrence.title)
                }
            }

            if let actual = suggestion.actualEstimate, actual.differs(from: suggestion.estimateMinutes) {
                HStack(spacing: 6) {
                    Label("Tasks like this usually take \(formatMinutes(actual.minutes)).", systemImage: "hourglass")
                        .foregroundStyle(Theme.warning)
                    Button("Use \(formatMinutes(actual.minutes))") { model.estimateOverride = actual.minutes }.buttonStyle(.link)
                }
                .font(.caption)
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
                    get: { model.priorityOverride ?? model.resolved?.priority ?? .medium },
                    set: { model.priorityOverride = $0 }
                )) {
                    ForEach(Priority.allCases.reversed(), id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: 140)

                Text("Category").font(.caption).foregroundStyle(.secondary)
                Picker("Category", selection: Binding(
                    get: { model.categoryOverride ?? model.resolved?.categoryID },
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
                    get: { model.estimateOverride ?? model.resolved?.estimateMinutes ?? 30 },
                    set: { model.estimateOverride = $0 }
                )) {
                    ForEach(estimateChoices, id: \.self) {
                        Text(formatMinutes($0)).tag($0)
                    }
                }
                .labelsHidden()
                .frame(width: 140)

                Text("Deadline").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    if let due = deadline {
                        DatePicker(
                            "Deadline",
                            selection: Binding(get: { due }, set: { model.dueOverride = .some($0) }),
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .labelsHidden()
                        .datePickerStyle(.field)
                        Button {
                            model.dueOverride = .some(nil)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("No deadline")
                        .accessibilityLabel("Remove deadline")
                    } else {
                        Button("Add deadline") {
                            let day = selectedDay ?? app.today
                            model.dueOverride = .some(app.calendar.date(day: day, minutesFromMidnight: app.settings.workdayEndMinutes))
                        }
                    }
                }
            }
            if !model.projects.isEmpty {
                GridRow {
                    Text("Project").font(.caption).foregroundStyle(.secondary)
                    Picker("Project", selection: $model.projectID) {
                        Text("None").tag(ProjectID?.none)
                        ForEach(model.projects) { Text($0.title).tag(ProjectID?.some($0.id)) }
                    }
                    .labelsHidden()
                    .gridCellColumns(3)
                    .frame(maxWidth: 300, alignment: .leading)
                }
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

    /// The usual lengths, plus the one in effect ("~1h 20m" is not one of them).
    private var estimateChoices: [Int] {
        let current = model.estimateOverride ?? model.resolved?.estimateMinutes ?? 30
        return Set([5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240, current]).sorted()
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
            close()
        }
    }
}

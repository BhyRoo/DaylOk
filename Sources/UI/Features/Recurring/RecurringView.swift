import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class RecurringModel {
    var templates: [RecurrenceTemplate] = []
    var recommendations: [RecurrenceRecommendation] = []
    var occurrenceCounts: [TemplateID: Int] = [:]
    var isLoading = true
    var isCreating = false

    func load(_ app: AppModel) async {
        do {
            templates = try await app.environment.recurring.allTemplates()
            recommendations = try await app.environment.recurring.recommendations()
            occurrenceCounts = try await app.environment.queries.occurrenceCounts(for: templates.map(\.id))
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

struct RecurringView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model: RecurringModel

    init(model: RecurringModel = RecurringModel()) {
        _model = ViewState(wrappedValue: model)
    }

    var body: some View {
        @Bindable var model = model

        PageScaffold(
            title: "Recurring",
            subtitle: "\(model.templates.count(where: { $0.isActive })) active rule(s)",
            toolbar: {
                Button { model.isCreating = true } label: {
                    Label("New rule", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
        ) {
            if !model.recommendations.isEmpty {
                Card(
                    "Suggested from your history",
                    subtitle: "Approve one and it becomes a recurring task; dismiss it and it stays out of your way",
                    systemImage: "sparkles"
                ) {
                    VStack(spacing: 10) {
                        ForEach(model.recommendations) { recommendation in
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(recommendation.representativeTitle).font(.body.weight(.medium))
                                    Text("\(recommendation.rule.title) · \(Int(recommendation.confidence * 100))% confidence · \(recommendation.occurrenceCount) occurrences")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(recommendation.evidence).font(.caption2).foregroundStyle(.tertiary)
                                }
                                Spacer()
                                Button("Dismiss") {
                                    Task { await app.perform { try await app.environment.recurring.dismiss(recommendation) } }
                                }
                                .controlSize(.small)
                                Button("Approve") {
                                    Task { await app.perform { _ = try await app.environment.recurring.accept(recommendation) } }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            if recommendation.id != model.recommendations.last?.id { Divider().opacity(0.4) }
                        }
                    }
                }
            }

            Card("Recurring rules", systemImage: "repeat") {
                if model.templates.isEmpty {
                    EmptyStateView(
                        systemImage: "repeat",
                        title: model.isLoading ? "Loading…" : "No recurring work yet",
                        message: "Kynora watches what you actually repeat and suggests rules. You can also create one by hand.",
                        actionTitle: "Create a rule",
                        action: { model.isCreating = true }
                    )
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(model.templates.enumerated()), id: \.element.id) { index, template in
                            templateRow(template)
                            if index < model.templates.count - 1 { Divider().opacity(0.4) }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $model.isCreating) {
            RecurrenceEditor().environment(app)
        }
        .task(id: app.dataVersion) { await model.load(app) }
    }

    private func templateRow(_ template: RecurrenceTemplate) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(template.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(template.isActive ? .primary : .secondary)
                HStack(spacing: 6) {
                    chip("repeat", template.rule.title)
                    PriorityBadge(priority: template.priority, compact: true)
                    CategoryChip(category: app.category(template.categoryID))
                    if let minutes = template.estimatedMinutes { chip("timer", formatMinutes(minutes)) }
                    if let start = template.scheduledStartMinutes {
                        chip("clock", app.formattedMinutesOfDay(start))
                    }
                    if template.source == .recommended {
                        chip("sparkles", "From your history")
                    }
                    chip("number", "\(model.occurrenceCounts[template.id] ?? 0) generated")
                }
            }
            Spacer()
            Toggle("Active", isOn: Binding(
                get: { template.isActive },
                set: { value in
                    Task {
                        await app.perform {
                            try await app.environment.recurring.setActive(template.id, isActive: value)
                        }
                    }
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()

            Menu {
                Button("Generate now") {
                    Task { await app.perform { _ = try await app.environment.recurring.generateOccurrences() } }
                }
                Divider()
                Button("Delete rule, keep generated tasks") {
                    Task {
                        await app.perform {
                            try await app.environment.recurring.delete(template.id, removeFutureOccurrences: false)
                        }
                    }
                }
                Button("Delete rule and future occurrences", role: .destructive) {
                    Task {
                        await app.perform {
                            try await app.environment.recurring.delete(template.id, removeFutureOccurrences: true)
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .help("Rule actions")
            .accessibilityLabel("Rule actions")
            .frame(width: 28)
        }
        .padding(.vertical, 6)
    }

    private func chip(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 9))
            Text(text).font(.caption2)
        }
        .foregroundStyle(.secondary)
    }
}

/// Create a recurring rule by hand.
struct RecurrenceEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @ViewState private var title = ""
    @ViewState private var categoryID: CategoryID?
    @ViewState private var priority: Priority = .medium
    @ViewState private var estimate = 30
    @ViewState private var kind: Kind = .weekdays
    @ViewState private var weekdays: Set<Weekday> = [.monday]
    @ViewState private var interval = 2
    @ViewState private var dayOfMonth = 1
    @ViewState private var hasStartTime = false
    @ViewState private var startTime = Date()

    enum Kind: String, CaseIterable, Identifiable {
        case daily, weekdays, weekly, monthly, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .daily: "Every day"
            case .weekdays: "Every weekday"
            case .weekly: "Weekly"
            case .monthly: "Monthly"
            case .custom: "Custom interval"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New recurring task").font(.title3.weight(.semibold))

            Form {
                TextField("Title", text: $title)

                Picker("Category", selection: $categoryID) {
                    Text("None").tag(CategoryID?.none)
                    ForEach(app.categories) { Text($0.name).tag(CategoryID?.some($0.id)) }
                }
                Picker("Priority", selection: $priority) {
                    ForEach(Priority.allCases.reversed(), id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Estimate", selection: $estimate) {
                    ForEach([5, 10, 15, 20, 30, 45, 60, 90, 120, 180], id: \.self) {
                        Text(formatMinutes($0)).tag($0)
                    }
                }

                Picker("Repeats", selection: $kind) {
                    ForEach(Kind.allCases) { Text($0.title).tag($0) }
                }

                switch kind {
                case .weekly:
                    HStack(spacing: 4) {
                        ForEach(Weekday.allCases, id: \.self) { weekday in
                            Toggle(weekday.shortName, isOn: Binding(
                                get: { weekdays.contains(weekday) },
                                set: { isOn in
                                    if isOn { weekdays.insert(weekday) } else { weekdays.remove(weekday) }
                                }
                            ))
                            .toggleStyle(.button)
                            .controlSize(.small)
                        }
                    }
                case .monthly:
                    Picker("Day of month", selection: $dayOfMonth) {
                        ForEach(1...31, id: \.self) { Text("\($0)").tag($0) }
                    }
                case .custom:
                    Stepper("Every \(interval) days", value: $interval, in: 2...90)
                default:
                    EmptyView()
                }

                Toggle("Start at a set time", isOn: $hasStartTime)
                if hasStartTime {
                    DatePicker("Time", selection: $startTime, displayedComponents: .hourAndMinute)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Create") { create() }
                    .buttonStyle(.borderedProminent)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 460)
    }

    private func create() {
        let rule: RecurrenceRule = switch kind {
        case .daily: .daily(interval: 1)
        case .weekdays: .weekdays
        case .weekly: .weekly(interval: 1, days: weekdays)
        case .monthly: .monthly(interval: 1, dayOfMonth: dayOfMonth)
        case .custom: .everyNDays(interval)
        }
        let startMinutes = hasStartTime ? app.calendar.minutesFromMidnight(startTime) : nil
        let newTitle = title
        let newCategory = categoryID
        let newPriority = priority
        let newEstimate = estimate

        Task {
            let success = await app.perform {
                _ = try await app.environment.recurring.createTemplate(
                    title: newTitle,
                    categoryID: newCategory,
                    priority: newPriority,
                    estimatedMinutes: newEstimate,
                    rule: rule,
                    startMinutes: startMinutes
                )
            }
            if success { dismiss() }
        }
    }
}

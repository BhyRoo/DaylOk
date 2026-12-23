import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class DailyReviewModel {
    var review: DailyReview?
    var summary = ""
    var blockers = ""
    var carryReason = ""
    var selectedForCarryOver: Set<TaskID> = []
    var isLoading = true

    func load(_ app: AppModel, day: EpochDay) async {
        do {
            let result = try await app.environment.planning.review(for: day)
            review = result
            summary = result.plan?.summary ?? ""
            blockers = result.plan?.blockers ?? ""
            selectedForCarryOver = Set(result.incomplete.map(\.id))
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

/// End of day: what got done, what did not, why, and what moves to tomorrow.
struct DailyReviewView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @ViewState private var model: DailyReviewModel
    var day: EpochDay

    init(day: EpochDay, model: DailyReviewModel = DailyReviewModel()) {
        self.day = day
        _model = ViewState(wrappedValue: model)
    }

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let review = model.review {
                        summaryTiles(review)
                        if !review.completed.isEmpty {
                            Card("Completed", subtitle: formatTaskCount(review.completed.count), systemImage: "checkmark.circle") {
                                taskList(review.completed, review: review, selectable: false)
                            }
                        }
                        if !review.incomplete.isEmpty {
                            Card(
                                "Still open",
                                subtitle: "Pick what moves to tomorrow — nothing is dropped automatically",
                                systemImage: "circle.dashed"
                            ) {
                                taskList(review.incomplete, review: review, selectable: true)
                            }
                        }
                        notesSection
                    } else if model.isLoading {
                        ProgressView().frame(maxWidth: .infinity).padding(40)
                    }
                }
                .padding(Theme.Metrics.gutter)
            }
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: app.dataVersion) { await model.load(app, day: day) }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Daily Review").font(.system(size: 20, weight: .semibold))
                Text(app.formattedDate(day, style: .full)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let review = model.review, review.plan?.reviewedAt != nil {
                Label("Reviewed", systemImage: "checkmark.seal.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.success)
            }
        }
        .padding(Theme.Metrics.gutter)
    }

    private func summaryTiles(_ review: DailyReview) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            MetricTile(
                title: "Completed",
                value: "\(review.completed.count)",
                caption: "\(formatPercent(review.completionRate)) of planned work",
                tint: Theme.success,
                systemImage: "checkmark.circle"
            )
            MetricTile(
                title: "Still open",
                value: "\(review.incomplete.count)",
                caption: review.requiresAttention.isEmpty
                    ? "Nothing high-priority outstanding"
                    : "\(review.requiresAttention.count) high-priority",
                tint: Theme.warning,
                systemImage: "circle.dashed"
            )
            MetricTile(
                title: "Planned time",
                value: formatMinutes(review.workload.plannedMinutes),
                caption: "Capacity \(formatMinutes(review.workload.capacityMinutes))",
                tint: Theme.accent,
                systemImage: "calendar"
            )
            MetricTile(
                title: "Logged time",
                value: formatMinutes(review.workload.actualMinutes),
                caption: accuracyCaption(review),
                tint: Theme.loggedTime,
                systemImage: "stopwatch"
            )
        }
    }

    private func accuracyCaption(_ review: DailyReview) -> String {
        guard review.workload.plannedMinutes > 0, review.workload.actualMinutes > 0 else {
            return "No time logged"
        }
        let ratio = Double(review.workload.actualMinutes) / Double(review.workload.plannedMinutes)
        return "\(formatPercent(ratio)) of the estimate"
    }

    private func taskList(_ tasks: [WorkTask], review: DailyReview, selectable: Bool) -> some View {
        // One scheduler for the whole list rather than one per row.
        let scheduler = TaskScheduler(timeSource: app.environment.timeSource, settings: app.settings)
        return VStack(spacing: 0) {
            ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                HStack(spacing: 8) {
                    if selectable {
                        Toggle("Carry “\(task.title)” over to tomorrow", isOn: Binding(
                            get: { model.selectedForCarryOver.contains(task.id) },
                            set: { isOn in
                                if isOn { model.selectedForCarryOver.insert(task.id) }
                                else { model.selectedForCarryOver.remove(task.id) }
                            }
                        ))
                        .labelsHidden()
                        .help("Carry this over to tomorrow")
                    }
                    TaskRow(
                        task: task,
                        health: scheduler.health(of: task),
                        actualMinutes: review.actualMinutesByTask[task.id]
                    )
                }
                if index < tasks.count - 1 { Divider().opacity(0.4) }
            }
        }
    }

    @ViewBuilder
    private var notesSection: some View {
        @Bindable var model = model

        Card("How did the day go?", systemImage: "text.bubble") {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel(text: "Summary")
                    TextEditor(text: $model.summary)
                        .font(.body)
                        .frame(height: 64)
                        .padding(6)
                        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel(text: "Blockers")
                    TextEditor(text: $model.blockers)
                        .font(.body)
                        .frame(height: 48)
                        .padding(6)
                        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel(text: "Reason for anything that slipped")
                    TextField("Kept for the record on each carried-over task", text: $model.carryReason)
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            if let review = model.review, !review.incomplete.isEmpty {
                Text("\(formatTaskCount(model.selectedForCarryOver.count)) will move to tomorrow")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Close") { dismiss() }
            Button("Save review") { save(carryOver: false) }
            Button("Save & carry over") { save(carryOver: true) }
                .buttonStyle(.borderedProminent)
                .disabled(model.selectedForCarryOver.isEmpty)
        }
        .padding(Theme.Metrics.gutter)
    }

    private func save(carryOver: Bool) {
        let summary = model.summary
        let blockers = model.blockers
        let reason = model.carryReason.trimmingCharacters(in: .whitespaces)
        let ids = Array(model.selectedForCarryOver)
        let tomorrow = day.adding(days: 1)

        Task {
            let success = await app.perform {
                try await app.environment.planning.saveReview(day: day, summary: summary, blockers: blockers)
                if carryOver, !ids.isEmpty {
                    try await app.environment.planning.carryOver(
                        ids,
                        to: tomorrow,
                        reason: reason.isEmpty ? nil : reason
                    )
                }
            }
            if success { dismiss() }
        }
    }
}

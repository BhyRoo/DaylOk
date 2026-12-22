import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class TodayPlanningModel {
    var proposal: TodayPlanProposal?
    var recommendations: [RecurrenceRecommendation] = []
    var workload: Workload?
    var warnings: [PlanWarning] = []
    var plan: DailyPlan?
    var remainingCapacity: RemainingCapacity?
    var openTodayTasks: [TaskID: WorkTask] = [:]
    var isLoading = true
    var carryOverReason = ""

    func load(_ app: AppModel, day: EpochDay) async {
        do {
            let environment = app.environment
            recommendations = try await environment.recurring.recommendations()
            proposal = try await environment.planning.todayPlanProposal(for: day, recommendations: recommendations)
            let result = try await environment.planning.workload(for: day)
            workload = result.workload
            warnings = result.warnings
            plan = try await environment.planning.plan(for: day)

            // Fetched independently of the review buckets above: a task
            // planned for today can land in any one of several buckets
            // (carried-over, due-today, high-priority, recurring…), so the
            // buckets alone aren't a reliable "every open task planned for
            // today" list — this is.
            let openToday = try await environment.planning.tasks(on: day).filter(\.status.isOpen)
            openTodayTasks = Dictionary(uniqueKeysWithValues: openToday.map { ($0.id, $0) })
            remainingCapacity = day == app.today ? try await environment.planning.remainingCapacityToday() : nil
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

/// Plan today's work, and keep an eye on today while you're in it.
///
/// This used to be a once-a-day "morning planning" ritual; it still opens
/// with the same six review buckets, but it stays relevant all day because it
/// also tracks how much of the working day is actually left and whether
/// what's still open will realistically fit before it ends.
struct TodayPlanningView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model: TodayPlanningModel

    init(model: TodayPlanningModel = TodayPlanningModel()) {
        _model = ViewState(wrappedValue: model)
    }

    private var day: EpochDay { app.today }

    var body: some View {
        PageScaffold(
            title: "Today Planning",
            subtitle: app.formattedDate(day, style: .full),
            toolbar: { toolbar }
        ) {
            timeRemainingCard

            if let workload = model.workload {
                Card(
                    "Planned load",
                    subtitle: model.plan?.isConfirmed == true
                        ? "Confirmed at \(app.formattedTime(model.plan?.confirmedAt ?? Date()))"
                        : "Not confirmed yet",
                    systemImage: "gauge.with.dots.needle.33percent"
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        WorkloadMeter(workload: workload)
                        Divider()
                        WarningList(warnings: model.warnings)
                    }
                }
            }

            if let proposal = model.proposal {
                if !proposal.alreadyPlanned.isEmpty {
                    bucket(
                        "Today's plan",
                        subtitle: "Arrange the order you intend to work in",
                        symbol: "checklist",
                        tasks: proposal.alreadyPlanned,
                        isPlanned: true
                    )
                }
                bucket(
                    "Carried over",
                    subtitle: "Unfinished work from earlier days — nothing is dropped silently",
                    symbol: "arrow.uturn.forward",
                    tasks: proposal.carriedOver,
                    showsCarryOverReason: true
                )
                bucket(
                    "Due today",
                    subtitle: "Deadlines that land today",
                    symbol: "flag",
                    tasks: proposal.dueToday
                )
                bucket(
                    "High priority",
                    subtitle: "Critical and high-priority work that is not scheduled yet",
                    symbol: "flame",
                    tasks: proposal.highPriority
                )
                bucket(
                    "Recurring today",
                    subtitle: "Generated from your recurring rules",
                    symbol: "repeat",
                    tasks: proposal.recurringDue
                )
                bucket(
                    "Upcoming deadlines",
                    subtitle: "Within the next seven days",
                    symbol: "calendar.badge.clock",
                    tasks: proposal.upcomingDeadlines
                )
                recommendationsCard
            } else if model.isLoading {
                ProgressView().frame(maxWidth: .infinity).padding(40)
            }
        }
        .taskDetailPanel()
        .task(id: app.dataVersion) { await model.load(app, day: day) }
    }

    // MARK: - Time left today

    @ViewBuilder
    private var timeRemainingCard: some View {
        if let capacity = model.remainingCapacity, capacity.hasWorkdayStarted {
            Card(
                capacity.hasWorkdayEnded ? "Workday has ended" : "Time left today",
                subtitle: timeRemainingSubtitle(capacity),
                systemImage: capacity.hasWorkdayEnded ? "moon.zzz" : "clock"
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(formatMinutes(capacity.remainingMinutes))
                            .font(.system(size: 28, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(capacity.hasWorkdayEnded ? .secondary : .primary)
                        Text(capacity.hasWorkdayEnded ? "left — the day is over" : "left today")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    let atRisk = capacity.atRiskTaskIDs.compactMap { model.openTodayTasks[$0] }
                    let fitting = capacity.fittingTaskIDs.compactMap { model.openTodayTasks[$0] }

                    if !atRisk.isEmpty {
                        Text(fitSummary(fittingCount: fitting.count, atRisk: atRisk, overflow: capacity.overflowMinutes))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        VStack(spacing: 0) {
                            ForEach(Array(atRisk.enumerated()), id: \.element.id) { index, task in
                                HStack(spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(Theme.warning)
                                    Text(task.title).font(.callout).lineLimit(1)
                                    Spacer()
                                    Text(formatMinutes(task.plannedMinutes(default: app.settings.defaultEstimateMinutes)))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { app.selectedTaskID = task.id }
                                .padding(.vertical, 2)
                                if index < atRisk.count - 1 { Divider().opacity(0.4) }
                            }
                        }

                        Button("Move \(atRisk.count == 1 ? "it" : "these") to tomorrow") {
                            moveToTomorrow(atRisk.map(\.id))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else if !fitting.isEmpty {
                        Text("Everything still open today should comfortably fit.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Nothing left open for today.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func timeRemainingSubtitle(_ capacity: RemainingCapacity) -> String {
        let endLabel = app.formattedMinutesOfDay(app.settings.workdayEndMinutes)
        return capacity.hasWorkdayEnded ? "Ended at \(endLabel)" : "Until \(endLabel)"
    }

    private func fitSummary(fittingCount: Int, atRisk: [WorkTask], overflow: Int) -> String {
        let total = fittingCount + atRisk.count
        return "\(fittingCount) of \(total) remaining task(s) should fit; "
            + "\(atRisk.count) probably won't — about \(formatMinutes(overflow)) more than there's time for."
    }

    private func moveToTomorrow(_ ids: [TaskID]) {
        let tomorrow = day.adding(days: 1)
        Task {
            await app.perform {
                try await app.environment.planning.carryOver(ids, to: tomorrow, reason: "Ran out of time today")
            }
        }
    }

    // MARK: - Toolbar

    @ViewBuilder
    private var toolbar: some View {
        HStack(spacing: 8) {
            Button { app.openQuickAdd() } label: { Label("Quick Add", systemImage: "plus") }
            Button {
                Task {
                    await app.perform {
                        _ = try await app.environment.planning.confirmPlan(day: day)
                    }
                    app.destination = .workload
                }
            } label: {
                Label(model.plan?.isConfirmed == true ? "Re-confirm plan" : "Confirm plan", systemImage: "checkmark.seal")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Buckets

    @ViewBuilder
    private func bucket(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        symbol: String,
        tasks: [WorkTask],
        isPlanned: Bool = false,
        showsCarryOverReason: Bool = false
    ) -> some View {
        if !tasks.isEmpty {
            Card(title, subtitle: subtitle, systemImage: symbol) {
                VStack(spacing: 0) {
                    if showsCarryOverReason {
                        HStack {
                            TextField("Reason for the delay (optional)", text: Binding(
                                get: { model.carryOverReason },
                                set: { model.carryOverReason = $0 }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                        }
                        .padding(.bottom, 6)
                    }

                    TaskList(tasks, options: TaskListOptions(showsPlannedDay: !isPlanned)) { task, index in
                        if isPlanned {
                            plannedControls(task: task, index: index, count: tasks.count)
                        } else {
                            Button {
                                add(task)
                            } label: {
                                Label("Add to today's plan", systemImage: "plus.circle")
                                    .labelStyle(.iconOnly)
                                    .font(.system(size: 16))
                            }
                            .buttonStyle(.plain)
                            .help("Add to today's plan")
                        }
                    }
                }
            } accessory: {
                if !isPlanned {
                    Button("Add all") { addAll(tasks) }.buttonStyle(.link)
                }
            }
        }
    }

    private func plannedControls(task: WorkTask, index: Int, count: Int) -> some View {
        HStack(spacing: 2) {
            Button {
                move(task, by: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.plain)
            .disabled(index == 0)
            .help("Move up")
            .accessibilityLabel("Move up")

            Button {
                move(task, by: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.plain)
            .disabled(index == count - 1)
            .help("Move down")
            .accessibilityLabel("Move down")

            Button {
                app.send(.removeFromPlan, to: task.id)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .help("Remove from today")
            .accessibilityLabel("Remove from today")
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var recommendationsCard: some View {
        if !model.recommendations.isEmpty {
            Card(
                "Recurring work we noticed",
                subtitle: "Found in your own history — nothing repeats until you approve it",
                systemImage: "sparkles"
            ) {
                VStack(spacing: 10) {
                    ForEach(model.recommendations) { recommendation in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(recommendation.representativeTitle).font(.body.weight(.medium))
                                Text("\(recommendation.rule.title) · \(Int(recommendation.confidence * 100))% confidence")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(recommendation.evidence)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Button("Not now") {
                                Task { await app.perform { try await app.environment.recurring.dismiss(recommendation) } }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Button("Make recurring") {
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
    }

    // MARK: - Actions

    private func add(_ task: WorkTask) {
        let reason = model.carryOverReason.trimmingCharacters(in: .whitespaces)
        Task {
            await app.perform {
                _ = try await app.environment.planning.addToPlan(
                    task.id,
                    day: day,
                    reason: reason.isEmpty ? nil : reason
                )
            }
        }
    }

    private func addAll(_ tasks: [WorkTask]) {
        let reason = model.carryOverReason.trimmingCharacters(in: .whitespaces)
        let ids = tasks.map(\.id)
        Task {
            await app.perform {
                for id in ids {
                    _ = try await app.environment.planning.addToPlan(
                        id,
                        day: day,
                        reason: reason.isEmpty ? nil : reason
                    )
                }
            }
        }
    }

    private func move(_ task: WorkTask, by offset: Int) {
        guard let planned = model.proposal?.alreadyPlanned,
              let index = planned.firstIndex(where: { $0.id == task.id })
        else { return }
        var ordered = planned
        let target = index + offset
        guard ordered.indices.contains(target) else { return }
        ordered.swapAt(index, target)
        let ids = ordered.map(\.id)
        Task {
            await app.perform { try await app.environment.planning.reorder(ids, on: day) }
        }
    }
}

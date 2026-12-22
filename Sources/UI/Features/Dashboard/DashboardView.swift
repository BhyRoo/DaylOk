import SwiftUI
import Charts
import Domain
import Services

@MainActor
@Observable
final class DashboardModel {
    var summary: DashboardSummary?
    var isLoading = true

    func load(_ app: AppModel) async {
        do {
            summary = try await app.environment.analytics.dashboard()
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

struct DashboardView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model: DashboardModel

    init(model: DashboardModel = DashboardModel()) {
        _model = ViewState(wrappedValue: model)
    }

    var body: some View {
        PageScaffold(
            title: "Dashboard",
            subtitle: app.formattedDate(app.today, style: .full),
            toolbar: { toolbar }
        ) {
            if let summary = model.summary, isFirstRun(summary) {
                welcome
            } else if let summary = model.summary {
                metrics(summary)
                if !summary.warnings.isEmpty {
                    Card("Needs your attention", systemImage: "exclamationmark.triangle") {
                        WarningList(warnings: summary.warnings)
                    }
                }
                HStack(alignment: .top, spacing: 16) {
                    todayCard(summary)
                    attentionCard(summary)
                }
                HStack(alignment: .top, spacing: 16) {
                    weekChart(summary)
                    distributionChart(summary)
                }
                estimateCard(summary)
            } else if model.isLoading {
                ProgressView().frame(maxWidth: .infinity).padding(40)
            }
        }
        .task(id: app.dataVersion) { await model.load(app) }
    }

    /// Nothing recorded at all — a brand-new install deserves a welcome, not a
    /// grid of zeroes and empty charts.
    private func isFirstRun(_ summary: DashboardSummary) -> Bool {
        summary.plannedToday.isEmpty
            && summary.inboxCount == 0
            && summary.monthStatistics.totalTasks == 0
            && summary.weekStatistics.totalTasks == 0
            && summary.overdue.isEmpty
            && summary.criticalAndHigh.isEmpty
    }

    private var welcome: some View {
        Card {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Welcome to Kynora").font(.title2.weight(.semibold))
                    Text("Track Your Day. Grow Every Day.")
                        .font(.headline)
                        .foregroundStyle(.tint)
                    Text("Record work in seconds; plan and track it as the day goes on.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 12) {
                    step(
                        "1", "Capture",
                        "Press ⌘N and type one line. Priority, category, duration and timing are read from what you wrote — or inferred from your past work."
                    )
                    step(
                        "2", "Plan each morning",
                        "Today Planning gathers yesterday's leftovers, today's deadlines and your recurring work, warns you before the day is overbooked, and tracks how much of the working day is actually left."
                    )
                    step(
                        "3", "Track and review",
                        "Start and pause real work sessions, add progress notes, then close the day in the Daily Review and carry the rest forward."
                    )
                    step(
                        "4", "Report",
                        "Export any period to Excel — task summary, work log, productivity figures and a Gantt chart."
                    )
                }

                HStack(spacing: 10) {
                    Button { app.openQuickAdd() } label: {
                        Label("Capture your first task", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    Button { app.destination = .todayPlanning } label: {
                        Label("Open Today Planning", systemImage: "sun.horizon")
                    }
                    if app.notificationPermission == .notDetermined {
                        Button { Task { await app.requestNotificationPermission() } } label: {
                            Label("Enable reminders", systemImage: "bell.badge")
                        }
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func step(_ number: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.caption.weight(.bold).monospacedDigit())
                .frame(width: 20, height: 20)
                .background(Color.accentColor.opacity(0.18), in: Circle())
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var toolbar: some View {
        HStack(spacing: 8) {
            if app.notificationPermission == .notDetermined || app.notificationPermission == .denied {
                Button {
                    Task { await app.requestNotificationPermission() }
                } label: {
                    Label("Enable reminders", systemImage: "bell.badge")
                }
                .help("Kynora uses macOS notifications for deadlines and overdue work")
            }
            Button { app.destination = .todayPlanning } label: {
                Label("Plan today", systemImage: "sun.horizon")
            }
            Button { app.isReviewPresented = true } label: {
                Label("Review", systemImage: "moon.stars")
            }
        }
    }

    private func metrics(_ summary: DashboardSummary) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4),
            spacing: 12
        ) {
            MetricTile(
                title: "Planned today",
                value: "\(summary.plannedToday.count)",
                caption: "\(formatMinutes(summary.workload.plannedMinutes)) of work",
                tint: .accentColor,
                systemImage: "checklist"
            )
            MetricTile(
                title: "Completed",
                value: "\(summary.completedToday)",
                caption: summary.remainingToday > 0 ? "\(summary.remainingToday) still open" : "All clear",
                tint: Theme.success,
                systemImage: "checkmark.circle"
            )
            MetricTile(
                title: "Needs attention",
                value: "\(summary.overdue.count + summary.delayed.count)",
                caption: "\(summary.overdue.count) overdue · \(summary.delayed.count) delayed",
                tint: Theme.danger,
                systemImage: "exclamationmark.triangle"
            )
            MetricTile(
                title: "Logged today",
                value: formatMinutes(summary.workload.actualMinutes),
                caption: "Estimated \(formatMinutes(summary.workload.plannedMinutes))",
                tint: Theme.loggedTime,
                systemImage: "stopwatch"
            )
        }
    }

    private func todayCard(_ summary: DashboardSummary) -> some View {
        Card(
            "Today",
            subtitle: summary.planConfirmed ? "Plan confirmed" : "Plan not confirmed yet",
            systemImage: "sun.max",
            accessory: AnyView(
                Button("Open") { app.destination = .workload }.buttonStyle(.link)
            )
        ) {
            VStack(alignment: .leading, spacing: 10) {
                WorkloadMeter(workload: summary.workload, showsLabels: true)
                if summary.plannedToday.isEmpty {
                    Text("Nothing planned. Start with Today Planning.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(summary.plannedToday.prefix(5)) { task in
                        compactRow(task)
                    }
                    if summary.plannedToday.count > 5 {
                        Text("+\(summary.plannedToday.count - 5) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func attentionCard(_ summary: DashboardSummary) -> some View {
        let tasks = Array((summary.overdue + summary.delayed + summary.criticalAndHigh).prefix(6))
        return Card("Critical & overdue", systemImage: "flame") {
            if tasks.isEmpty {
                Text("Nothing is slipping.").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(deduplicated(tasks)) { task in compactRow(task) }
                }
            }
        }
    }

    private func weekChart(_ summary: DashboardSummary) -> some View {
        Card(
            "This week",
            subtitle: "\(summary.weekStatistics.completedTasks) completed · "
                + "\(formatPercent(summary.weekStatistics.completionRate)) completion rate",
            systemImage: "chart.bar"
        ) {
            Chart(summary.weekStatistics.days) { day in
                BarMark(
                    x: .value("Day", app.calendar.date(from: day.day), unit: .day),
                    y: .value("Completed", day.completedCount)
                )
                .foregroundStyle(Color.accentColor.gradient)
                .cornerRadius(3)

                LineMark(
                    x: .value("Day", app.calendar.date(from: day.day), unit: .day),
                    y: .value("Planned", day.plannedCount)
                )
                .foregroundStyle(Theme.warning)
                .symbol(.circle)
            }
            .chartLegend(.hidden)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { value in
                    AxisValueLabel(format: .dateTime.weekday(.narrow))
                    AxisGridLine().foregroundStyle(Theme.hairline)
                }
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 150)
        }
    }

    private func distributionChart(_ summary: DashboardSummary) -> some View {
        Card(
            "This month by category",
            subtitle: "\(formatTaskCount(summary.monthStatistics.totalTasks)) recorded",
            systemImage: "folder"
        ) {
            BreakdownBars(slices: summary.monthStatistics.byCategory, limit: 6)
                .frame(minHeight: 150, alignment: .top)
        }
    }

    private func estimateCard(_ summary: DashboardSummary) -> some View {
        let statistics = summary.monthStatistics
        return Card(
            "Estimated vs actual — this month",
            subtitle: statistics.estimatedMinutes > 0
                ? "\(formatPercent(Double(statistics.actualMinutes) / Double(max(1, statistics.estimatedMinutes)))) of estimate"
                : "No estimates yet",
            systemImage: "scalemass"
        ) {
            Chart(statistics.days) { day in
                AreaMark(
                    x: .value("Day", app.calendar.date(from: day.day), unit: .day),
                    y: .value("Estimated", day.estimatedMinutes)
                )
                .foregroundStyle(Color.accentColor.opacity(0.18))

                LineMark(
                    x: .value("Day", app.calendar.date(from: day.day), unit: .day),
                    y: .value("Actual", day.actualMinutes)
                )
                .foregroundStyle(Theme.success)
                .interpolationMethod(.monotone)
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 140)
        }
    }

    private func compactRow(_ task: WorkTask) -> some View {
        let scheduler = TaskScheduler(timeSource: app.environment.timeSource, settings: app.settings)
        let health = scheduler.health(of: task)
        return HStack(spacing: 8) {
            HealthDot(health: health)
            Text(task.title).font(.callout).lineLimit(1)
            Spacer(minLength: 6)
            PriorityBadge(priority: task.priority, compact: true)
            if let day = task.plannedDay, day != app.today {
                Text(app.dayLabel(day)).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { open(task) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open(task) }
    }

    private func open(_ task: WorkTask) {
        app.selectedTaskID = task.id
        app.destination = .workload
    }

    private func deduplicated(_ tasks: [WorkTask]) -> [WorkTask] {
        var seen = Set<TaskID>()
        return tasks.filter { seen.insert($0.id).inserted }
    }
}

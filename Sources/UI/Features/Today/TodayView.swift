import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class TodayModel {
    var plan: DailyPlan?
    var tasks: [WorkTask] = []
    var workload = Workload(
        day: EpochDay(0), capacityMinutes: 480, plannedMinutes: 0,
        completedMinutes: 0, actualMinutes: 0, taskCount: 0, completedCount: 0
    )
    var warnings: [PlanWarning] = []
    var agenda: DayAgenda?
    var proposal: TodayPlanProposal?
    var actualMinutes: [TaskID: Int] = [:]
    var sessions: [TaskID: [WorkSession]] = [:]
    var velocity: Velocity?
    var running: [(task: WorkTask, session: WorkSession)] = []
    var isLoaded = false
    var searchText = ""
    var showsCompleted = true

    var isPlanned: Bool { plan?.isConfirmed == true }

    func load(_ app: AppModel, day: EpochDay) async {
        do {
            let environment = app.environment
            let plan = try await environment.planning.plan(for: day)
            let tasks = try await environment.planning.tasks(on: day)
            let result = try await environment.planning.workload(for: day)
            let agenda = try await environment.calendar.agendas(in: day...day).first
            let running = try await environment.tasks.runningTasks()
            // Before the day is planned, the page only needs the counts that
            // invite the user to plan it.
            let proposal = plan?.isConfirmed == true
                ? nil
                : try await environment.planning.todayPlanProposal(for: day)

            let velocity = try await environment.planning.velocity(for: day)
            let now = environment.timeSource.now
            let sessionsByTask = try await environment.tasks.sessions(for: tasks.map(\.id))
            var minutes: [TaskID: Int] = [:]
            for (taskID, sessions) in sessionsByTask {
                let total = sessions.reduce(0) { $0 + $1.seconds(now: now) / 60 }
                if total > 0 { minutes[taskID] = total }
            }
            try Task.checkCancellation()

            self.plan = plan
            self.tasks = tasks
            workload = result.workload
            warnings = result.warnings
            self.agenda = agenda
            self.running = running
            self.proposal = proposal
            actualMinutes = minutes
            sessions = sessionsByTask
            self.velocity = velocity
            isLoaded = true
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
    }

    func filtered() -> [WorkTask] {
        var result = tasks
        if !showsCompleted { result = result.filter { $0.status != .completed } }
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            result = result.filter {
                $0.title.lowercased().contains(query) || $0.details.lowercased().contains(query)
            }
        }
        return result
    }
}

/// Today: planning and doing in one place.
///
/// Until today's plan is confirmed there is no workload to show — the page
/// invites the user to plan the day in the Today Planning sheet instead.
/// Once confirmed it becomes the workload: the day's Gantt timeline (tasks
/// and meetings), the running work and the plan itself.
struct TodayView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model: TodayModel
    /// Same two views as the planning sheet: the plan (progress + tasks) or the Gantt.
    @ViewState private var tab: TodayPlanningSheet.DayTab = .plan

    init(model: TodayModel = TodayModel()) {
        _model = ViewState(wrappedValue: model)
    }

    private var day: EpochDay { app.today }

    var body: some View {
        @Bindable var model = model

        PageScaffold(
            title: "Today",
            subtitle: app.formattedDate(day, style: .full),
            // The Gantt tab fills the window instead of scrolling the page.
            scrolls: !(model.isPlanned && tab == .gantt),
            toolbar: { toolbar }
        ) {
            FocusBanner()
            ForEach(model.running, id: \.task.id) { running in
                RunningTaskCard(task: running.task, session: running.session)
            }

            if model.isPlanned {
                workload
            } else if model.isLoaded {
                PlanYourDayCard(model: model)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(40)
            }
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search today")
        .taskDetailPanel()
        .task(id: app.dataVersion) { await model.load(app, day: day) }
    }

    /// Full labels when there is room; icons only when the detail panel
    /// narrows the page, instead of truncating every label.
    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            toolbarItems(compact: false)
            toolbarItems(compact: true)
        }
    }

    @ViewBuilder
    private func toolbarItems(compact: Bool) -> some View {
        @Bindable var model = model
        HStack(spacing: 10) {
            WorkingHoursButton(day: day, plan: model.plan)
            if model.isPlanned {
                Toggle(isOn: $model.showsCompleted) {
                    if !compact { Text("Show completed") }
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption)
                .help("Show completed")
                Button {
                    app.openPlanning()
                } label: {
                    Label("Edit plan", systemImage: "slider.horizontal.3")
                }
                .help("Edit plan")
                Button {
                    app.isReviewPresented = true
                } label: {
                    Label("Daily Review", systemImage: "moon.stars")
                }
                .help("Close out the day")
            } else {
                Button { app.openQuickAdd() } label: { Label("Quick Add", systemImage: "plus") }
            }
        }
        .iconOnlyLabels(compact)
        .fixedSize()
    }

    // MARK: - Workload (after the day is planned)

    private var ganttRows: [GanttRow] {
        DayGanttBuilder(calendar: app.calendar, defaultEstimateMinutes: app.settings.defaultEstimateMinutes)
            .rows(
                day: day,
                tasks: model.filtered(),
                sessions: model.sessions,
                events: model.agenda?.ganttEvents ?? [],
                now: app.environment.timeSource.now
            )
    }

    @ViewBuilder
    private var workload: some View {
        if !model.warnings.isEmpty || !(model.agenda?.conflicts.isEmpty ?? true) {
            Card("Watch out", systemImage: "exclamationmark.triangle") {
                VStack(alignment: .leading, spacing: 8) {
                    WarningList(warnings: model.warnings)
                    ForEach(meetingConflicts) { conflict in
                        Label(
                            "“\(conflict.first.title)” and “\(conflict.second.title)” overlap by \(formatMinutes(conflict.overlapMinutes))",
                            systemImage: "calendar.badge.exclamationmark"
                        )
                        .font(.callout)
                        .foregroundStyle(Theme.warning)
                    }
                }
            }
        }

        Picker("View", selection: $tab) {
            ForEach(TodayPlanningSheet.DayTab.allCases) { tab in
                Label(tab.title, systemImage: tab.symbol).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()

        switch tab {
        case .plan:
            PlanProgressCard(rows: ganttRows, workload: model.workload, velocity: model.velocity)
            taskList
        case .gantt:
            Card(
                "Today's Gantt",
                subtitle: "Plan against actual — actual grows from Start, Pause and Complete",
                systemImage: "chart.bar.doc.horizontal"
            ) {
                GanttChartView(
                    rows: ganttRows,
                    now: app.environment.timeSource.now,
                    calendar: app.calendar,
                    hours: app.workingHours(model.plan),
                    selectedTaskID: app.selectedTaskID,
                    fillsHeight: true,
                    onSelect: { app.selectedTaskID = $0 }
                )
            }
        }
    }

    /// Conflicts that involve a meeting; task–task clashes are already in the
    /// planner's warnings.
    private var meetingConflicts: [AgendaConflict] {
        (model.agenda?.conflicts ?? []).filter { conflict in
            if case .event = conflict.first { return true }
            if case .event = conflict.second { return true }
            return false
        }
    }

    private var taskList: some View {
        let tasks = model.filtered()
        let open = tasks.filter { $0.status.isOpen }
        let done = tasks.filter { !$0.status.isOpen }

        return Card(
            "Plan",
            subtitle: "\(open.count) open · \(done.count) finished",
            systemImage: "checklist"
        ) {
            if tasks.isEmpty {
                EmptyStateView(
                    systemImage: "sun.horizon",
                    title: "Nothing left on today's plan",
                    message: "Add more in Today Planning, or capture something with ⌘N.",
                    actionTitle: "Edit plan",
                    action: { app.openPlanning() }
                )
            } else {
                let options = listOptions
                VStack(spacing: 0) {
                    TaskList(open, options: options)
                    if !done.isEmpty {
                        Divider().padding(.vertical, 6)
                        SectionLabel(text: "Completed", count: done.count)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        TaskList(done, options: options)
                    }
                }
            }
        } accessory: {
            Button("Edit plan") { app.openPlanning() }.buttonStyle(.link)
        }
    }

    private var listOptions: TaskListOptions {
        TaskListOptions(
            showsCompletionToggle: true,
            showsStartPause: true,
            highlightsSelection: true,
            actualMinutes: model.actualMinutes,
            runningTaskIDs: Set(model.running.map(\.task.id))
        )
    }
}

/// Shown until today's plan is confirmed: what is waiting to be planned, and
/// the way into the Today Planning sheet.
private struct PlanYourDayCard: View {
    @Environment(AppModel.self) private var app
    var model: TodayModel

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "sun.horizon.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Plan your day").font(.title2.weight(.semibold))
                        Text("Choose what today is for — carried-over work, deadlines and meetings — and give each task its time on the day's timeline. Your workload appears here once the plan is confirmed.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: 12) {
                    stat("Carried over", count: model.proposal?.carriedOver.count ?? 0, symbol: "arrow.uturn.forward", tint: Theme.warning)
                    stat("Due today", count: model.proposal?.dueToday.count ?? 0, symbol: "flag", tint: Theme.danger)
                    stat("Meetings", count: model.agenda?.events.filter(\.blocksTime).count ?? 0, symbol: "calendar", tint: Theme.informational)
                    stat("On today", count: model.tasks.filter(\.status.isOpen).count, symbol: "checklist", tint: Theme.success)
                }

                Button {
                    app.openPlanning()
                } label: {
                    Label("Plan today", systemImage: "calendar.day.timeline.leading")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    private func stat(_ title: LocalizedStringKey, count: Int, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(count > 0 ? tint : .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

/// How the day is going: tasks done, plan versus actual time, story points
/// against the user's velocity.
private struct PlanProgressCard: View {
    var rows: [GanttRow]
    var workload: Workload
    var velocity: Velocity?

    var body: some View {
        let tasks = rows.compactMap(\.task)
        let done = tasks.filter { $0.status == .completed }.count
        let finished = rows.filter(\.isCompleted)
        let plannedDone = finished.reduce(0) { $0 + $1.plannedMinutes }
        let actualDone = finished.reduce(0) { $0 + $1.actualMinutes }
        Card("Progress", systemImage: "gauge.with.dots.needle.67percent") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    tile(
                        "Tasks done",
                        value: "\(done)/\(tasks.count)",
                        caption: tasks.isEmpty ? "" : formatPercent(Double(done) / Double(tasks.count)),
                        ratio: tasks.isEmpty ? 0 : Double(done) / Double(tasks.count),
                        tint: Theme.success
                    )
                    tile(
                        "Finished: actual vs plan",
                        value: "\(formatMinutes(actualDone)) / \(formatMinutes(plannedDone))",
                        caption: varianceCaption(actual: actualDone, planned: plannedDone),
                        ratio: plannedDone > 0 ? Double(actualDone) / Double(plannedDone) : 0,
                        tint: actualDone <= plannedDone ? Theme.success : Theme.warning
                    )
                    if let velocity {
                        tile(
                            "Points today",
                            value: "\(velocity.completedToday)/\(velocity.plannedToday) pt",
                            caption: velocity.days > 0
                                ? String(localized: "Velocity \(velocity.pointsPerDay.formatted(.number.precision(.fractionLength(1)))) pt/day")
                                : String(localized: "No velocity yet"),
                            ratio: velocity.todayProgress,
                            tint: Theme.accent
                        )
                    }
                }
                WorkloadMeter(workload: workload)
            }
        }
    }

    private func varianceCaption(actual: Int, planned: Int) -> String {
        guard planned > 0, actual > 0 else { return String(localized: "Nothing finished yet") }
        let difference = actual - planned
        if difference == 0 { return String(localized: "Right on plan") }
        return difference < 0
            ? String(localized: "\(formatMinutes(-difference)) faster than planned")
            : String(localized: "\(formatMinutes(difference)) over plan")
    }

    private func tile(_ title: LocalizedStringKey, value: String, caption: String, ratio: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
            ProgressView(value: min(max(ratio, 0), 1)).tint(tint)
            Text(caption).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

/// "Working on" card for one running task.
///
/// The once-a-second timer lives in its own view on purpose: only this view
/// reads `app.tick`, so the Today page — and the task inspector beside it —
/// is not rebuilt every second while something is running.
private struct RunningTaskCard: View {
    @Environment(AppModel.self) private var app
    var task: WorkTask
    var session: WorkSession

    var body: some View {
        Card {
            HStack(spacing: 14) {
                Image(systemName: "record.circle")
                    .font(.system(size: 22))
                    .foregroundStyle(Theme.danger)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Working on").font(.caption).foregroundStyle(.secondary)
                    Text(task.title).font(.headline)
                }
                Spacer()
                RunningTimerText(session: session)
            }
        } accessory: {
            FocusMenu(task: task)
            Button {
                app.send(.pause, to: task.id)
            } label: {
                Label(TaskCommand.pause.title, systemImage: TaskCommand.pause.symbolName)
            }
            .buttonStyle(.bordered)
        }
        .contentShape(Rectangle())
        .onTapGesture { app.selectedTaskID = task.id }
    }
}

private struct RunningTimerText: View {
    @Environment(AppModel.self) private var app
    var session: WorkSession

    var body: some View {
        // Reading the tick is what makes this redraw once a second.
        let _ = app.tick
        Text(formatDuration(seconds: session.seconds(now: app.environment.timeSource.now)))
            .font(.system(size: 24, weight: .medium, design: .rounded))
            .monospacedDigit()
    }
}

extension View {
    /// Icon-only labels when `isOn`, the view's own style otherwise.
    @ViewBuilder
    func iconOnlyLabels(_ isOn: Bool) -> some View {
        if isOn { labelStyle(.iconOnly) } else { self }
    }
}

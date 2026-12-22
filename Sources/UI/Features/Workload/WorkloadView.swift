import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class WorkloadModel {
    var tasks: [WorkTask] = []
    var workload = Workload(
        day: EpochDay(0), capacityMinutes: 480, plannedMinutes: 0,
        completedMinutes: 0, actualMinutes: 0, taskCount: 0, completedCount: 0
    )
    var warnings: [PlanWarning] = []
    var actualMinutes: [TaskID: Int] = [:]
    var running: [(task: WorkTask, session: WorkSession)] = []
    var isLoaded = false
    var searchText = ""
    var showsCompleted = true

    func load(_ app: AppModel, day: EpochDay) async {
        do {
            let environment = app.environment
            tasks = try await environment.planning.tasks(on: day)
            let result = try await environment.planning.workload(for: day)
            workload = result.workload
            warnings = result.warnings
            running = try await environment.tasks.runningTasks()

            let now = environment.timeSource.now
            var minutes: [TaskID: Int] = [:]
            for (taskID, sessions) in try await environment.tasks.sessions(for: tasks.map(\.id)) {
                let total = sessions.reduce(0) { $0 + $1.seconds(now: now) / 60 }
                if total > 0 { minutes[taskID] = total }
            }
            actualMinutes = minutes
            isLoaded = true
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

struct WorkloadView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model: WorkloadModel

    init(model: WorkloadModel = WorkloadModel()) {
        _model = ViewState(wrappedValue: model)
    }

    private var day: EpochDay { app.today }

    var body: some View {
        @Bindable var app = app
        let scheduler = TaskScheduler(timeSource: app.environment.timeSource, settings: app.settings)

        PageScaffold(
            title: "Workload",
            subtitle: app.formattedDate(day, style: .full),
            toolbar: { toolbar }
        ) {
            if !model.warnings.isEmpty {
                Card("Watch out", systemImage: "exclamationmark.triangle") {
                    WarningList(warnings: model.warnings)
                }
            }

            Card(
                "Today's schedule",
                subtitle: "Scheduled tasks, packed into lanes where times overlap",
                systemImage: "calendar.day.timeline.leading"
            ) {
                DayTimelineView(
                    tasks: model.tasks,
                    now: app.environment.timeSource.now,
                    defaultEstimateMinutes: app.settings.defaultEstimateMinutes,
                    health: { scheduler.health(of: $0) },
                    selectedTaskID: app.selectedTaskID,
                    onSelect: { app.selectedTaskID = $0 }
                )
            }

            Card("Workload", systemImage: "gauge.with.dots.needle.33percent") {
                WorkloadMeter(workload: model.workload)
            }

            ForEach(model.running, id: \.task.id) { running in
                RunningTaskCard(task: running.task, session: running.session)
            }

            taskList
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search workload")
        .taskDetailPanel()
        .task(id: app.dataVersion) { await model.load(app, day: day) }
    }

    @ViewBuilder
    private var toolbar: some View {
        @Bindable var model = model
        HStack(spacing: 10) {
            Toggle("Show completed", isOn: $model.showsCompleted)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption)
            Button {
                app.isReviewPresented = true
            } label: {
                Label("Daily Review", systemImage: "moon.stars")
            }
            .help("Close out the day")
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
                    title: model.isLoaded ? "Nothing planned yet" : "Loading…",
                    message: "Start the day in Today Planning, or capture something with ⌘N.",
                    actionTitle: "Open Today Planning",
                    action: { app.destination = .todayPlanning }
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

/// "Working on" card for one running task.
///
/// The once-a-second timer lives in its own view on purpose: only this view
/// reads `app.tick`, so the Workload page — and the task inspector beside it —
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

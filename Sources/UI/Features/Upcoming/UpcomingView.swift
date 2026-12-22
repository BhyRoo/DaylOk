import SwiftUI
import Domain

@MainActor
@Observable
final class UpcomingModel {
    var byDay: [(day: EpochDay, tasks: [WorkTask])] = []
    var unscheduledWithDeadline: [WorkTask] = []
    var isLoading = true

    struct LoadKey: Hashable {
        var dataVersion: Int
        var horizonDays: Int
    }

    /// One load per key change, debounced; a superseded load is cancelled
    /// and never writes its stale result.
    func reload(_ app: AppModel, horizonDays: Int, debounce: Duration = .milliseconds(150)) async {
        do {
            if !isLoading { try await Task.sleep(for: debounce) }
            let queries = app.environment.queries
            let byDay = try await queries.upcoming(from: app.today, horizonDays: horizonDays)
            let unscheduled = try await queries.unscheduledWithDeadline()
            try Task.checkCancellation()
            self.byDay = byDay
            unscheduledWithDeadline = unscheduled
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

/// The next two weeks at a glance.
struct UpcomingView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model: UpcomingModel

    init(model: UpcomingModel = UpcomingModel()) {
        _model = ViewState(wrappedValue: model)
    }
    @ViewState private var horizon = 14

    var body: some View {
        PageScaffold(
            title: "Upcoming",
            subtitle: String(localized: "Scheduled work for the next \(horizon) days"),
            toolbar: {
                Picker("Horizon", selection: $horizon) {
                    Text("7 days").tag(7)
                    Text("14 days").tag(14)
                    Text("30 days").tag(30)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 230)
            }
        ) {
            if model.byDay.isEmpty, !model.isLoading {
                Card {
                    EmptyStateView(
                        systemImage: "calendar",
                        title: "Nothing scheduled ahead",
                        message: "Plan work from the Inbox, or let recurring rules fill the days."
                    )
                }
            }

            ForEach(model.byDay, id: \.day) { entry in
                Card(
                    app.dayLabel(entry.day).capitalized,
                    subtitle: "\(app.formattedDate(entry.day)) · \(formatMinutes(totalMinutes(entry.tasks)))",
                    systemImage: entry.day == app.today ? "sun.max" : "calendar"
                ) {
                    TaskList(entry.tasks)
                }
            }

            if !model.unscheduledWithDeadline.isEmpty {
                Card(
                    "Deadlines without a day",
                    subtitle: "These have a due date but no planned day yet",
                    systemImage: "exclamationmark.bubble"
                ) {
                    TaskList(model.unscheduledWithDeadline) { task, _ in
                        Button("Plan") {
                            let day = task.dueAt.map { app.calendar.epochDay(for: $0) } ?? app.today
                            app.send(.plan(on: day), to: task.id)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .taskDetailPanel()
        .task(id: UpcomingModel.LoadKey(dataVersion: app.dataVersion, horizonDays: horizon)) {
            await model.reload(app, horizonDays: horizon)
        }
    }

    private func totalMinutes(_ tasks: [WorkTask]) -> Int {
        tasks.reduce(0) { $0 + $1.plannedMinutes(default: app.settings.defaultEstimateMinutes) }
    }
}

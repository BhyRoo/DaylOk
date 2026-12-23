import SwiftUI
import Domain
import Services

/// Look back at a week, then give next week its work.
struct WeeklyReviewView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @ViewState private var review: WeeklyReview?
    @ViewState private var agendas: [DayAgenda] = []
    @ViewState private var loads: [EpochDay: DayLoad] = [:]
    @ViewState private var backlog: [WorkTask] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Weekly Review").font(.title2.weight(.semibold))
                    if let review { Text("\(span(review.lastWeek)) → \(span(review.nextWeek))").foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(Theme.Metrics.gutter)
            Divider()
            if let review {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        lastWeek(review)
                        nextWeek(review)
                        toPlace(review)
                    }
                    .padding(Theme.Metrics.gutter)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: app.dataVersion) { await load() }
    }

    private func load() async {
        do {
            let review = try await app.environment.insights.weeklyReview()
            let agendas = try await app.environment.calendar.agendas(in: review.nextWeek)
            let loads = try await app.environment.insights.loads(for: agendas)
            let backlog = try await app.environment.queries.backlog()
            try Task.checkCancellation()
            self.review = review
            self.agendas = agendas
            self.loads = loads
            self.backlog = backlog
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
    }

    private func lastWeek(_ review: WeeklyReview) -> some View {
        Card("Looking back", subtitle: "\(span(review.lastWeek))", systemImage: "clock.arrow.circlepath") {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                    MetricTile(title: "Completed", value: "\(review.statistics.completedTasks)",
                               caption: "of \(formatTaskCount(review.statistics.totalTasks))", tint: Theme.success, systemImage: "checkmark.circle")
                    MetricTile(title: "Logged", value: formatMinutes(review.statistics.actualMinutes),
                               caption: "\(formatMinutes(review.statistics.estimatedMinutes)) estimated", tint: Theme.loggedTime, systemImage: "stopwatch")
                    MetricTile(title: "Points", value: "\(review.completedPoints)", caption: "finished that week",
                               tint: Theme.accent, systemImage: "bolt")
                    MetricTile(title: "Velocity", value: review.pointsPerDay.formatted(.number.precision(.fractionLength(1))),
                               caption: "points per working day", tint: Theme.accent, systemImage: "speedometer")
                }
                if let overrun = review.insights.overruns.first {
                    Label("\(overrun.name) took \(formatPercent(overrun.ratio - 1)) longer than estimated.", systemImage: "hourglass")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !review.oftenDelayed.isEmpty {
                    SectionLabel(text: "Often put off", count: review.oftenDelayed.count)
                    ForEach(review.oftenDelayed.prefix(5)) { task in
                        placeRow(task, note: "Moved \(task.carriedOverCount) times", days: review.nextWeek)
                    }
                }
            }
        }
    }

    private func nextWeek(_ review: WeeklyReview) -> some View {
        Card("The week ahead", subtitle: "\(span(review.nextWeek))", systemImage: "calendar") {
            HStack(alignment: .top, spacing: 8) {
                ForEach(agendas, id: \.day) { agenda in
                    let load = loads[agenda.day]
                    VStack(alignment: .leading, spacing: 5) {
                        Text(app.calendar.date(from: agenda.day).formatted(.dateTime.weekday(.abbreviated).day()))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(agenda.day == app.today ? Theme.accent : .primary)
                        if let load {
                            LoadBar(load: load)
                            Text(formatMinutes(load.plannedMinutes)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        ForEach(agenda.tasks.filter(\.status.isOpen).prefix(4)) { task in
                            Text(task.title).font(.caption2).lineLimit(1)
                        }
                        let more = agenda.tasks.count(where: \.status.isOpen) - 4
                        if more > 0 { Text("+\(more) more").font(.caption2).foregroundStyle(.secondary) }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
                    .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    @ViewBuilder
    private func toPlace(_ review: WeeklyReview) -> some View {
        let leftovers = review.leftovers.filter { task in !review.oftenDelayed.prefix(5).contains { $0.id == task.id } }
        Card("Give it a day", subtitle: "Left over from before, and your Backlog", systemImage: "tray.and.arrow.up") {
            if leftovers.isEmpty, backlog.isEmpty {
                Text("Nothing is waiting for a day.").foregroundStyle(.secondary)
            }
            VStack(spacing: 6) {
                ForEach(leftovers.prefix(20)) { task in
                    placeRow(task, note: "Was planned \(task.plannedDay.map { app.formattedDate($0) } ?? "")", days: review.nextWeek)
                }
                ForEach(backlog.prefix(20)) { placeRow($0, note: "Backlog", days: review.nextWeek) }
                if backlog.count > 20 {
                    Text("\(backlog.count - 20) more in the Backlog").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func placeRow(_ task: WorkTask, note: LocalizedStringKey, days: ClosedRange<EpochDay>) -> some View {
        HStack(spacing: 8) {
            PriorityBadge(priority: task.priority, compact: true)
            VStack(alignment: .leading, spacing: 1) {
                Text(task.title).lineLimit(1)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(formatMinutes(task.estimatedMinutes ?? app.settings.defaultEstimateMinutes))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Menu("Plan") {
                ForEach((days.lowerBound.value...days.upperBound.value).map { EpochDay($0) }.filter { $0 >= app.today }, id: \.self) { day in
                    Button(app.formattedDate(day, style: .full)) {
                        Task { await app.run(BulkAction.plan(on: day), on: [task.id]) }
                    }
                }
            }
            .fixedSize()
            .controlSize(.small)
        }
    }

    private func span(_ days: ClosedRange<EpochDay>) -> String {
        "\(app.formattedDate(days.lowerBound)) – \(app.formattedDate(days.upperBound))"
    }
}

/// How full a day is, as a small bar.
struct LoadBar: View {
    var load: DayLoad

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Color.primary.opacity(0.08))
            Capsule().fill(load.level.color).frame(width: proxy.size.width * min(1, fraction))
        }
        .frame(height: 3)
        .help(text)
        .accessibilityElement()
        .accessibilityLabel(text)
    }

    private var fraction: Double {
        load.capacityMinutes > 0 ? Double(load.plannedMinutes) / Double(load.capacityMinutes) : (load.plannedMinutes > 0 ? 1 : 0)
    }

    var text: String {
        load.capacityMinutes > 0
            ? "\(load.level.title): \(formatMinutes(load.plannedMinutes)) of \(formatMinutes(load.capacityMinutes))"
            : "\(load.level.title): \(formatMinutes(load.plannedMinutes)) on a day off"
    }
}

extension DayLoad.Level {
    var color: Color {
        switch self {
        case .free, .light: Theme.success
        case .full: Theme.caution
        case .overloaded: Theme.danger
        }
    }

    var title: String {
        switch self {
        case .free: String(localized: "Free")
        case .light: String(localized: "Room left")
        case .full: String(localized: "Full")
        case .overloaded: String(localized: "Overloaded")
        }
    }
}

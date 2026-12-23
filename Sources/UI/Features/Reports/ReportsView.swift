import SwiftUI
import Charts
import UniformTypeIdentifiers
import Domain
import Services

@MainActor
@Observable
final class ReportsModel {
    enum Period: String, CaseIterable, Identifiable {
        case week, month, quarter, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .week: "This week"
            case .month: "This month"
            case .quarter: "Last 90 days"
            case .custom: "Custom"
            }
        }
    }

    var period: Period = .week
    var customStart = Date()
    var customEnd = Date()
    var statistics: RangeStatistics?
    var insights: WorkInsights?
    var isLoading = true
    var isExporting = false
    var lastExportURL: URL?

    func range(_ app: AppModel) -> ClosedRange<Int> {
        let today = app.today
        switch period {
        case .week: return app.environment.analytics.weekRange(containing: today)
        case .month: return app.environment.analytics.monthRange(containing: today)
        case .quarter: return today.adding(days: -89).value...today.value
        case .custom:
            let start = app.calendar.epochDay(for: customStart).value
            let end = app.calendar.epochDay(for: customEnd).value
            return min(start, end)...max(start, end)
        }
    }

    func reportRange(_ app: AppModel) -> ReportRange {
        switch period {
        case .week: .week(containing: app.today)
        case .month: .month(containing: app.today)
        case .quarter, .custom: .custom(range(app))
        }
    }

    struct LoadKey: Hashable {
        var dataVersion: Int
        var period: Period
        var customStart: Date
        var customEnd: Date
    }

    func loadKey(_ app: AppModel) -> LoadKey {
        LoadKey(dataVersion: app.dataVersion, period: period, customStart: customStart, customEnd: customEnd)
    }

    /// One debounced load per key change (scrubbing a date picker fires many
    /// changes); a superseded load is cancelled and never writes.
    func reload(_ app: AppModel, debounce: Duration = .milliseconds(250)) async {
        do {
            if !isLoading { try await Task.sleep(for: debounce) }
            let fresh = try await app.environment.analytics.statistics(range: range(app))
            let insights = try await app.environment.insights.insights(range: range(app))
            try Task.checkCancellation()
            statistics = fresh
            self.insights = insights
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

struct ReportsView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model: ReportsModel

    init(model: ReportsModel = ReportsModel()) {
        _model = ViewState(wrappedValue: model)
    }

    var body: some View {
        @Bindable var model = model

        PageScaffold(
            title: "Reports & Analytics",
            subtitle: rangeSubtitle,
            toolbar: {
                HStack(spacing: 8) {
                    Picker("Period", selection: $model.period) {
                        ForEach(ReportsModel.Period.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 150)

                    Button("Weekly Review…", systemImage: "calendar.badge.checkmark") { app.router.isWeeklyReviewPresented = true }
                        .fixedSize()
                    Menu {
                        Button("Daily report") { export(.day(app.today)) }
                        Button("Weekly report") { export(.week(containing: app.today)) }
                        Button("Monthly report") { export(.month(containing: app.today)) }
                        Button("Selected range") { export(model.reportRange(app)) }
                        Divider()
                        Button("All history") { export(.all) }
                    } label: {
                        Label("Export to Excel", systemImage: "square.and.arrow.up")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 160)
                    .disabled(model.isExporting)
                }
            }
        ) {
            if model.period == .custom {
                Card("Custom range", systemImage: "calendar") {
                    HStack(spacing: 16) {
                        DatePicker("From", selection: $model.customStart, displayedComponents: .date)
                        DatePicker("To", selection: $model.customEnd, displayedComponents: .date)
                        Spacer()
                    }
                }
            }

            if let statistics = model.statistics {
                metrics(statistics)
                HStack(alignment: .top, spacing: 16) {
                    completionChart(statistics)
                    timeChart(statistics)
                }
                HStack(alignment: .top, spacing: 16) {
                    categoryChart(statistics)
                    priorityChart(statistics)
                }
                if let insights = model.insights { InsightsCard(insights: insights) }
                breakdownTable(statistics)
                ReportScreenshotsCard(range: statistics.range)
            } else if model.isLoading {
                ProgressView().frame(maxWidth: .infinity).padding(40)
            }

            if let url = model.lastExportURL {
                Card("Last export", systemImage: "doc.badge.arrow.up") {
                    HStack {
                        Text(url.lastPathComponent).font(.callout)
                        Spacer()
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        Button("Open") { NSWorkspace.shared.open(url) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .task(id: model.loadKey(app)) { await model.reload(app) }
    }

    private var rangeSubtitle: String {
        guard let statistics = model.statistics else { return "" }
        let start = EpochDay(statistics.range.lowerBound)
        let end = EpochDay(statistics.range.upperBound)
        return "\(app.formattedDate(start)) – \(app.formattedDate(end))"
    }

    private func metrics(_ statistics: RangeStatistics) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            MetricTile(
                title: "Tasks",
                value: "\(statistics.totalTasks)",
                caption: "\(statistics.completedTasks) completed · \(statistics.openTasks) open",
                systemImage: "tray.full"
            )
            MetricTile(
                title: "Completion rate",
                value: "\(Int(statistics.completionRate * 100))%",
                caption: String(format: "%.1f tasks/day", statistics.averageDailyCompleted),
                tint: Theme.success,
                systemImage: "checkmark.seal"
            )
            MetricTile(
                title: "Estimated",
                value: formatMinutes(statistics.estimatedMinutes),
                caption: "Planned effort",
                tint: Theme.accent,
                systemImage: "calendar"
            )
            MetricTile(
                title: "Actual",
                value: formatMinutes(statistics.actualMinutes),
                caption: statistics.estimatedMinutes > 0
                    ? "\(Int(Double(statistics.actualMinutes) / Double(statistics.estimatedMinutes) * 100))% of estimate"
                    : "No estimates",
                tint: Theme.loggedTime,
                systemImage: "stopwatch"
            )
        }
    }

    private func completionChart(_ statistics: RangeStatistics) -> some View {
        Card("Completed per day", systemImage: "chart.bar.xaxis") {
            Chart(statistics.days) { day in
                BarMark(
                    x: .value("Day", app.calendar.date(from: day.day), unit: .day),
                    y: .value("Completed", day.completedCount)
                )
                .foregroundStyle(Theme.accent.gradient)
                .cornerRadius(2)
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 160)
        }
    }

    private func timeChart(_ statistics: RangeStatistics) -> some View {
        Card("Estimated vs actual minutes", systemImage: "chart.xyaxis.line") {
            Chart(statistics.days) { day in
                LineMark(
                    x: .value("Day", app.calendar.date(from: day.day), unit: .day),
                    y: .value("Minutes", day.estimatedMinutes),
                    series: .value("Series", "Estimated")
                )
                .foregroundStyle(Theme.accent)
                LineMark(
                    x: .value("Day", app.calendar.date(from: day.day), unit: .day),
                    y: .value("Minutes", day.actualMinutes),
                    series: .value("Series", "Actual")
                )
                .foregroundStyle(Theme.success)
            }
            .chartForegroundStyleScale([
                "Estimated": Theme.accent,
                "Actual": Theme.success,
            ])
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 160)
        }
    }

    private func categoryChart(_ statistics: RangeStatistics) -> some View {
        Card("By category", subtitle: "Tasks and time spent", systemImage: "folder") {
            BreakdownBars(slices: statistics.byCategory, limit: 8)
                .frame(minHeight: 160, alignment: .top)
        }
    }

    private func priorityChart(_ statistics: RangeStatistics) -> some View {
        Card("By priority", subtitle: "Where the attention went", systemImage: "flag") {
            BreakdownBars(slices: statistics.byPriority, limit: 4)
                .frame(minHeight: 160, alignment: .top)
        }
    }

    private func breakdownTable(_ statistics: RangeStatistics) -> some View {
        Card("Day by day", systemImage: "tablecells") {
            VStack(spacing: 0) {
                HStack {
                    Text("Date").frame(width: 120, alignment: .leading)
                    Text("Planned").frame(width: 70, alignment: .trailing)
                    Text("Done").frame(width: 60, alignment: .trailing)
                    Text("Overdue").frame(width: 70, alignment: .trailing)
                    Text("Estimated").frame(width: 85, alignment: .trailing)
                    Text("Actual").frame(width: 70, alignment: .trailing)
                    Spacer()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)

                ForEach(statistics.days.filter { $0.plannedCount > 0 || $0.actualMinutes > 0 }) { day in
                    HStack {
                        Text(app.formattedDate(day.day, style: .medium)).frame(width: 120, alignment: .leading)
                        Text("\(day.plannedCount)").frame(width: 70, alignment: .trailing)
                        Text("\(day.completedCount)").frame(width: 60, alignment: .trailing)
                        Text("\(day.overdueCount)")
                            .frame(width: 70, alignment: .trailing)
                            .foregroundStyle(day.overdueCount > 0 ? Theme.danger : .primary)
                        Text(formatMinutes(day.estimatedMinutes)).frame(width: 85, alignment: .trailing)
                        Text(formatMinutes(day.actualMinutes)).frame(width: 70, alignment: .trailing)
                        Spacer()
                    }
                    .font(.caption.monospacedDigit())
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private func export(_ range: ReportRange) {
        model.isExporting = true
        let suggested = app.environment.export.suggestedFileName(for: range)

        let panel = NSSavePanel()
        panel.title = "Export \(range.title)"
        panel.nameFieldStringValue = suggested
        panel.allowedContentTypes = [UTType(filenameExtension: "xlsx") ?? .data]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            model.isExporting = false
            return
        }

        Task {
            let success = await app.perform {
                _ = try await app.environment.export.export(range: range, to: url)
            }
            model.isExporting = false
            if success { model.lastExportURL = url }
        }
    }
}

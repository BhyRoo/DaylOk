import SwiftUI
import Domain
import Services

public struct RootView: View {
    private let app: AppModel
    @ViewState private var sidebarCounts = SidebarCounts()

    public init(app: AppModel) {
        self.app = app
    }

    public var body: some View {
        @Bindable var app = app

        NavigationSplitView {
            SidebarView(counts: sidebarCounts)
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            detail
                .frame(minWidth: 620, minHeight: 520)
        }
        .background(WindowAccessor { window in app.mainWindow = window })
        .environment(app)
        .task {
            await app.bootstrap()
        }
        .task(id: app.dataVersion) {
            await sidebarCounts.reload(app)
        }
        .task {
            // Drives the running-timer display; idles while nothing runs.
            await app.clock.run()
        }
        .task(id: app.dataVersion) {
            // Re-derive overdue state in the background after every change.
            _ = await app.environment.overdueMonitor.check()
        }
        .sheet(isPresented: $app.isQuickAddPresented) {
            QuickAddView()
                .environment(app)
        }
        .sheet(isPresented: $app.isReviewPresented) {
            DailyReviewView(day: app.today)
                .environment(app)
                .frame(minWidth: 720, minHeight: 560)
        }
        .alert(
            "Maximum \(app.pendingStart?.limit ?? app.environment.tasks.maxRunningTasks) tasks running",
            isPresented: Binding(
                get: { app.pendingStart != nil },
                set: { if !$0 { app.pendingStart = nil } }
            ),
            presenting: app.pendingStart
        ) { pending in
            ForEach(pending.running) { running in
                Button("Stop “\(running.title)” and start") {
                    Task { await app.confirmPendingStart(stopping: running.id) }
                }
            }
            Button("Cancel", role: .cancel) { app.pendingStart = nil }
        } message: { pending in
            let runningTitles = pending.running.map { "“\($0.title)”" }.formatted(.list(type: .and))
            Text(
                "Only \(pending.limit) tasks can run at the same time. To start “\(pending.title)”, stop one of the running tasks first: \(runningTitles)."
            )
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { app.errors.message != nil },
                set: { if !$0 { app.errors.dismiss() } }
            )
        ) {
            Button("OK", role: .cancel) { app.errors.dismiss() }
        } message: {
            Text(app.errors.message ?? "")
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch app.destination {
        case .dashboard: DashboardView()
        case .inbox: InboxView()
        case .todayPlanning: TodayPlanningView()
        case .workload: WorkloadView()
        case .upcoming: UpcomingView()
        case .recurring: RecurringView()
        case .reports: ReportsView()
        }
    }
}

/// Badge counts shown in the sidebar.
@MainActor
@Observable
final class SidebarCounts {
    private(set) var snapshot = SidebarCountsSnapshot()

    var inbox: Int { snapshot.inbox }
    var today: Int { snapshot.today }
    var overdue: Int { snapshot.overdue }
    var upcoming: Int { snapshot.upcoming }

    func reload(_ app: AppModel) async {
        do {
            let fresh = try await app.environment.queries.sidebarCounts(today: app.today)
            try Task.checkCancellation()
            if fresh != snapshot { snapshot = fresh }
        } catch is CancellationError {
            // A newer reload replaced this one.
        } catch {
            app.present(error)
        }
    }

    func count(for destination: Destination) -> Int? {
        switch destination {
        case .inbox: inbox > 0 ? inbox : nil
        case .workload: today > 0 ? today : nil
        case .upcoming: upcoming > 0 ? upcoming : nil
        default: nil
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var app
    var counts: SidebarCounts

    var body: some View {
        @Bindable var app = app

        List(selection: $app.destination) {
            Section {
                ForEach([Destination.dashboard, .todayPlanning, .workload]) { row($0) }
            }
            Section("Work") {
                ForEach([Destination.inbox, .upcoming, .recurring]) { row($0) }
            }
            Section("Insight") {
                ForEach([Destination.reports]) { row($0) }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if counts.overdue > 0 {
                    Button {
                        app.destination = .workload
                    } label: {
                        Label("\(counts.overdue) need attention", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.warning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    app.openQuickAdd()
                } label: {
                    Label("Quick Add", systemImage: "plus.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("n", modifiers: .command)
            }
            .padding(10)
        }
    }

    private func row(_ destination: Destination) -> some View {
        NavigationLink(value: destination) {
            HStack {
                Label(destination.title, systemImage: destination.symbolName)
                Spacer()
                if let count = counts.count(for: destination) {
                    Text("\(count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .tag(destination)
    }
}

/// Shared page scaffold: title, subtitle, toolbar slot and scrolling body.
struct PageScaffold<Content: View, Toolbar: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var toolbar: Toolbar
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Metrics.sectionSpacing) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 22, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        if let subtitle {
                            Text(subtitle).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    toolbar
                }
                content
            }
            .padding(Theme.Metrics.gutter)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

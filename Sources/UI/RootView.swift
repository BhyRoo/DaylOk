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
        @Bindable var router = app.router

        NavigationSplitView {
            SidebarView(counts: sidebarCounts)
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            detail
                .environment(sidebarCounts)
                .frame(minWidth: 620, minHeight: 520)
                .overlay(alignment: .bottom) {
                    if !app.recentlyTrashed.isEmpty {
                        TrashUndoBanner(tasks: app.recentlyTrashed)
                            .padding(.bottom, 18)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.snappy, value: app.recentlyTrashed.map(\.id))
        }
        .background(WindowAccessor { window in
            app.mainWindow = window
            if let window { BellAccessory.install(in: window, app: app) }
        })
        .environment(app)
        .tint(Theme.accent)
        .task(id: app.dataVersion) {
            await sidebarCounts.reload(app)
        }
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Text("Kynora").font(.headline).padding(.horizontal, 6)
            }
        }
        .sheet(isPresented: $router.isSearchPresented) {
            SearchPalette().environment(app).tint(Theme.accent)
        }
        .sheet(isPresented: $router.isWeeklyReviewPresented) {
            WeeklyReviewView().environment(app).tint(Theme.accent).frame(width: 860, height: 640)
        }
        .sheet(isPresented: $router.isSetupOfferPresented) {
            SetupOfferView().environment(app)
        }
        .sheet(isPresented: $app.isQuickAddPresented) {
            QuickAddView()
                .environment(app)
                .tint(Theme.accent)
        }
        .sheet(item: $app.planningRequest) { request in
            TodayPlanningSheet(request: request)
                .environment(app)
                .tint(Theme.accent)
        }
        .sheet(isPresented: $app.isReviewPresented) {
            DailyReviewView(day: app.today)
                .environment(app)
                .tint(Theme.accent)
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
        case .backlog: BacklogView()
        case .today: TodayView()
        case .upcoming: UpcomingView()
        case .recurring: RecurringView()
        case .reports: ReportsView()
        case .trash: TrashView()
        case .habits: HabitsView()
        case .projects: ProjectsView()
        }
    }
}

/// Badge counts shown in the sidebar.
@MainActor
@Observable
final class SidebarCounts {
    private(set) var snapshot = SidebarCountsSnapshot()

    func count(for scope: TaskListScope) -> Int {
        switch scope {
        case .backlog: snapshot.backlog
        case .scheduled: snapshot.scheduled
        case .done: snapshot.done
        case .all: snapshot.all
        }
    }

    var backlog: Int { snapshot.backlog }
    var today: Int { snapshot.today }
    var overdue: Int { snapshot.overdue }
    var upcoming: Int { snapshot.upcoming }
    var trash: Int { snapshot.trash }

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
        case .backlog: backlog > 0 ? backlog : nil
        case .today: today > 0 ? today : nil
        case .upcoming: upcoming > 0 ? upcoming : nil
        case .trash: trash > 0 ? trash : nil
        default: nil
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var app
    var counts: SidebarCounts

    var body: some View {
        @Bindable var app = app

        // Trash lives as a tab inside Backlog, so it highlights Backlog.
        List(selection: Binding(
            get: { app.destination == .trash ? .backlog : app.destination },
            set: { app.destination = $0 }
        )) {
            Section {
                ForEach([Destination.dashboard, .today]) { row($0) }
            }
            Section {
                ForEach([Destination.backlog, .projects, .upcoming, .recurring]) { row($0) }
            } header: {
                sectionHeader("Work")
            }
            Section {
                ForEach([Destination.habits, .reports]) { row($0) }
            } header: {
                sectionHeader("Grow")
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top) {
            KynoraMark().frame(height: 34).frame(maxWidth: .infinity).padding(.top, 16).padding(.bottom, 20)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if counts.overdue > 0 {
                    Button {
                        app.destination = .today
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

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title).padding(.top, 14).padding(.bottom, 4)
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
    /// `false` pins the page to the window: the content gets the full height
    /// (a chart that fills it) and scrolls inside itself instead.
    var scrolls = true
    @ViewBuilder var toolbar: Toolbar
    @ViewBuilder var content: Content

    var body: some View {
        Group {
            if scrolls {
                ScrollView { page }
            } else {
                page.frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var page: some View {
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
}

/// "Moved to Trash — Undo", shown for a few seconds after a delete.
struct TrashUndoBanner: View {
    @Environment(AppModel.self) private var app
    var tasks: [WorkTask]

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "trash")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(tasks.count == 1 ? "Moved “\(tasks[0].title)” to Trash" : "Moved \(formatTaskCount(tasks.count)) to Trash")
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Undo") { Task { await app.run(.restoreFromTrash, on: Set(tasks.map(\.id))) } }
                .buttonStyle(.borderless)
                .fontWeight(.semibold)
                .keyboardShortcut("z", modifiers: .command)
            Button {
                app.recentlyTrashed = []
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .frame(maxWidth: 520)
        .task(id: tasks.map(\.id)) {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled, app.recentlyTrashed.map(\.id) == tasks.map(\.id) { app.recentlyTrashed = [] }
        }
    }
}

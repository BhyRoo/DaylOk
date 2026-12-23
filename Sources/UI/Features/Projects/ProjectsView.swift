import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class ProjectsModel {
    var overviews: [ProjectOverview] = []
    var tasks: [ProjectID: [WorkTask]] = [:]
    var expanded: Set<ProjectID> = []
    var isLoading = true

    func load(_ app: AppModel) async {
        do {
            let fresh = try await app.environment.projects.overviews(includeArchived: true)
            var tasks: [ProjectID: [WorkTask]] = [:]
            for id in expanded { tasks[id] = try await app.environment.projects.tasks(in: id) }
            try Task.checkCancellation()
            overviews = fresh
            self.tasks = tasks
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

/// Goals with a target date, and how far their tasks are.
struct ProjectsView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model = ProjectsModel()
    @ViewState private var editing: Project?
    @ViewState private var deleting: Project?

    private struct LoadKey: Hashable {
        var version: Int
        var expanded: Set<ProjectID>
    }

    var body: some View {
        let active = model.overviews.filter { $0.project.archivedAt == nil }
        let archived = model.overviews.filter { $0.project.archivedAt != nil }
        PageScaffold(title: "Projects", subtitle: "Tasks that lead to one goal", toolbar: {
            Button("New Project", systemImage: "plus") { editing = Project(title: "", createdAt: app.environment.timeSource.now) }
        }) {
            if active.isEmpty, !model.isLoading {
                Card {
                    EmptyStateView(
                        systemImage: "flag.pattern.checkered", title: "No projects yet",
                        message: "Group tasks that belong to one goal, give it a target date, and watch it move. Choose a task’s project in its details.",
                        actionTitle: "Add a project",
                        action: { editing = Project(title: "", createdAt: app.environment.timeSource.now) }
                    )
                }
            }
            ForEach(active) { card($0) }
            if !archived.isEmpty {
                Card("Archived", systemImage: "archivebox") {
                    ForEach(archived) { overview in
                        HStack {
                            Text(overview.project.title).foregroundStyle(.secondary)
                            Spacer()
                            Button("Restore") { run { try await $0.setArchived(false, overview.project) } }.controlSize(.small)
                            Button("Delete…", role: .destructive) { deleting = overview.project }.controlSize(.small)
                        }
                    }
                }
            }
        }
        .taskDetailPanel()
        .task(id: LoadKey(version: app.dataVersion, expanded: model.expanded)) { await model.load(app) }
        .sheet(item: $editing) { project in
            ProjectEditor(project: project, isNew: !model.overviews.contains { $0.id == project.id }).environment(app)
        }
        .alert("Delete “\(deleting?.title ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { project in
            Button("Delete Project", role: .destructive) { run { try await $0.delete(project.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its tasks stay; they just no longer belong to a project.")
        }
    }

    private func card(_ overview: ProjectOverview) -> some View {
        let project = overview.project, progress = overview.progress
        let isExpanded = model.expanded.contains(project.id)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Circle().fill(Color(hex: project.colorHex)).frame(width: 10, height: 10).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.title).font(.headline)
                        if !project.details.isEmpty {
                            Text(project.details).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer()
                    if let day = project.targetDay {
                        Label(app.formattedDate(day), systemImage: "flag")
                            .font(.caption).foregroundStyle(progress.isLate ? Theme.danger : .secondary)
                    }
                    Menu {
                        Button("Edit…") { editing = project }
                        Button("Archive") { run { try await $0.setArchived(true, project) } }
                        Divider()
                        Button("Delete…", role: .destructive) { deleting = project }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("More for \(project.title)")
                }
                ProgressView(value: progress.fraction).tint(Color(hex: project.colorHex))
                HStack {
                    Text("\(progress.done) of \(progress.total) done").monospacedDigit()
                    if progress.remainingMinutes > 0 { Text("· \(formatMinutes(progress.remainingMinutes)) left") }
                    if progress.isLate { Text("· past its target date").foregroundStyle(Theme.danger) }
                    Spacer()
                    if progress.total > 0 {
                        Button(isExpanded ? "Hide tasks" : "Show tasks") { model.expanded.formSymmetricDifference([project.id]) }
                            .buttonStyle(.link)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if isExpanded, let tasks = model.tasks[project.id] {
                    TaskList(tasks, options: TaskListOptions(showsPlannedDay: true, showsCompletionToggle: true, showsStartPause: true, highlightsSelection: true))
                }
            }
        }
    }

    private func run(_ operation: @escaping @Sendable (ProjectService) async throws -> Void) {
        let service = app.environment.projects
        Task { await app.perform { try await operation(service) } }
    }
}

struct ProjectEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @ViewState private var project: Project
    var isNew: Bool

    init(project: Project, isNew: Bool) {
        _project = ViewState(wrappedValue: project)
        self.isNew = isNew
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $project.title, prompt: Text("Launch the new website"))
                TextField("Goal", text: $project.details, prompt: Text("What is done when it is done?"), axis: .vertical).lineLimit(2...4)
                Toggle("Target date", isOn: Binding(
                    get: { project.targetDay != nil }, set: { project.targetDay = $0 ? app.today.adding(days: 30) : nil }
                ))
                if let day = project.targetDay {
                    DatePicker("Finish by", selection: Binding(
                        get: { app.calendar.date(from: day) }, set: { project.targetDay = app.calendar.epochDay(for: $0) }
                    ), displayedComponents: .date)
                }
                LabeledContent("Colour") { ColorChoice(hex: $project.colorHex) }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Project" : "Save") {
                    let project = project
                    Task { if await app.perform({ try await app.environment.projects.save(project) }) { dismiss() } }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(project.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(14)
        }
        .frame(width: 480, height: 340)
    }
}

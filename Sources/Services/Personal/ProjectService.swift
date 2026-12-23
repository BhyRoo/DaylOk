import Foundation
import Domain

public struct ProjectOverview: Identifiable, Sendable {
    public var id: ProjectID { project.id }
    public var project: Project
    public var progress: ProjectProgress
}

/// Projects group tasks; a task belongs to at most one.
public struct ProjectService: Sendable {
    let projects: any ProjectRepository
    let tasks: any TaskRepository
    let writer: any PersistenceWriting
    let timeSource: any TimeSource
    let settings: any SettingsProviding

    public func all(includeArchived: Bool = false) async throws -> [Project] {
        try await projects.projects().filter { includeArchived || $0.archivedAt == nil }
    }

    public func overviews(includeArchived: Bool = false) async throws -> [ProjectOverview] {
        let assigned = Dictionary(grouping: try await tasks.tasks(matching: TaskQuery()).filter { $0.projectID != nil }, by: \.projectID)
        return try await all(includeArchived: includeArchived).map { project in
            ProjectOverview(project: project, progress: ProjectProgress(
                project: project, tasks: assigned[project.id] ?? [],
                defaultEstimate: settings.current.defaultEstimateMinutes, today: timeSource.today
            ))
        }
    }

    /// Open tasks first, by day.
    public func tasks(in id: ProjectID) async throws -> [WorkTask] {
        try await tasks.tasks(matching: TaskQuery(projectID: id)).sorted {
            ($0.status.isOpen ? 0 : 1, $0.plannedDay?.value ?? .max, $0.planOrder, $0.createdAt)
                < ($1.status.isOpen ? 0 : 1, $1.plannedDay?.value ?? .max, $1.planOrder, $1.createdAt)
        }
    }

    public func save(_ project: Project) async throws {
        var project = project
        project.title = project.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !project.title.isEmpty else { throw DomainError.invalidInput("A project needs a name.") }
        var changes = ChangeSet()
        changes.projects = [project]
        try await writer.commit(changes)
    }

    public func setArchived(_ isArchived: Bool, _ project: Project) async throws {
        var project = project
        project.archivedAt = isArchived ? timeSource.now : nil
        try await save(project)
    }

    /// Deletes the project only; its tasks stay, without a project.
    public func delete(_ id: ProjectID) async throws {
        var changes = ChangeSet()
        changes.deletedProjectIDs = [id]
        try await writer.commit(changes)
    }
}

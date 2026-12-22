import Foundation
import Domain

/// Read-only task queries for the presentation layer.
///
/// The UI never reaches into `AppEnvironment.stack` (it is `internal`): every
/// read it needs is a named method here, so the shape of the database can
/// change without touching a single view.
public struct TaskQueries: Sendable {
    private let tasks: any TaskRepository
    private let timeSource: any TimeSource

    init(tasks: any TaskRepository, timeSource: any TimeSource) {
        self.tasks = tasks
        self.timeSource = timeSource
    }

    /// One task, or `nil` if it was deleted.
    public func task(id: TaskID) async throws -> WorkTask? {
        try await tasks.task(id: id)
    }

    /// Unscheduled capture, narrowed by the list filters.
    public func inbox(
        searchText: String? = nil,
        categoryIDs: Set<CategoryID> = [],
        priorities: Set<Priority> = []
    ) async throws -> [WorkTask] {
        var query = TaskQuery.inbox()
        let trimmed = searchText?.trimmingCharacters(in: .whitespaces) ?? ""
        query.searchText = trimmed.isEmpty ? nil : trimmed
        if !categoryIDs.isEmpty { query.categoryIDs = categoryIDs }
        if !priorities.isEmpty { query.priorities = priorities }
        return try await tasks.tasks(matching: query)
    }

    /// Open work planned from `day` through `day + horizonDays`, grouped by
    /// planned day in ascending order (plan order within each day).
    public func upcoming(from day: EpochDay, horizonDays: Int) async throws -> [(day: EpochDay, tasks: [WorkTask])] {
        let range = day.value...day.adding(days: max(0, horizonDays)).value
        let found = try await tasks.tasks(
            matching: TaskQuery(
                statuses: [.inbox, .planned, .inProgress, .paused],
                plannedDayRange: range,
                sort: .planOrder,
                ascending: true
            )
        )
        let grouped = Dictionary(grouping: found) { $0.plannedDay ?? day }
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }

    /// Inbox tasks that carry a deadline but have no planned day yet,
    /// soonest deadline first.
    public func unscheduledWithDeadline() async throws -> [WorkTask] {
        try await tasks
            .tasks(matching: TaskQuery(statuses: [.inbox], sort: .dueDate, ascending: true))
            .filter { $0.dueAt != nil }
    }

    /// How many tasks each template has generated so far.
    public func occurrenceCounts(for templateIDs: [TemplateID]) async throws -> [TemplateID: Int] {
        var counts: [TemplateID: Int] = [:]
        for id in templateIDs {
            counts[id] = try await tasks.count(matching: TaskQuery(templateID: id))
        }
        return counts
    }

    /// Badge numbers for the sidebar.
    public func sidebarCounts(today: EpochDay) async throws -> SidebarCountsSnapshot {
        let calendar = timeSource.calendar
        let now = timeSource.now
        let inbox = try await tasks.count(matching: .inbox())
        let planned = try await tasks.tasks(matching: .planned(on: today))
        let open = try await tasks.tasks(matching: .open())
        return SidebarCountsSnapshot(
            inbox: inbox,
            today: planned.count(where: { $0.status.isOpen }),
            overdue: open.count(where: {
                $0.isOverdue(at: now, calendar: calendar) || $0.isCarryOverCandidate(at: now, calendar: calendar)
            }),
            upcoming: open.count(where: { $0.plannedDay.map { $0 > today } ?? false })
        )
    }
}

/// The sidebar's badge numbers at one moment.
public struct SidebarCountsSnapshot: Hashable, Sendable {
    public var inbox: Int
    public var today: Int
    public var overdue: Int
    public var upcoming: Int

    public init(inbox: Int = 0, today: Int = 0, overdue: Int = 0, upcoming: Int = 0) {
        self.inbox = inbox
        self.today = today
        self.overdue = overdue
        self.upcoming = upcoming
    }
}

extension AppEnvironment {
    /// Read-only task queries for the UI. Cheap to create: it only holds
    /// references to the repository and the clock.
    public var queries: TaskQueries {
        TaskQueries(tasks: stack.tasks, timeSource: timeSource)
    }
}

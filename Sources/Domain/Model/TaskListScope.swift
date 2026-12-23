import Foundation

/// The tabs of the Backlog page. Every live task is in exactly one of
/// `backlog`, `scheduled` and `done`, so their counts add up to `all` and
/// nothing shown in Upcoming is missing from the page.
public enum TaskListScope: String, CaseIterable, Sendable {
    case backlog, scheduled, done, all

    public init(containing task: WorkTask) {
        if !task.status.isOpen {
            self = .done
        } else if task.status == .backlog, task.plannedDay == nil {
            self = .backlog
        } else {
            self = .scheduled
        }
    }

    public func contains(_ task: WorkTask) -> Bool {
        self == .all || self == TaskListScope(containing: task)
    }
}

/// Tasks of one planned day; `day` is `nil` for tasks without a date.
public struct TaskDayGroup: Identifiable, Hashable, Sendable {
    public var day: EpochDay?
    public var tasks: [WorkTask]

    public var id: Int? { day?.value }

    /// Groups by planned day — the day Upcoming shows the task on — keeping
    /// the given order inside each day. Undated tasks come first.
    public static func groups(of tasks: [WorkTask], newestFirst: Bool) -> [TaskDayGroup] {
        let byDay = Dictionary(grouping: tasks, by: \.plannedDay)
        let days = byDay.keys.compactMap { $0 }.sorted { newestFirst ? $0 > $1 : $0 < $1 }
        let undated = byDay[nil].map { [TaskDayGroup(day: nil, tasks: $0)] } ?? []
        return undated + days.map { TaskDayGroup(day: $0, tasks: byDay[$0] ?? []) }
    }
}

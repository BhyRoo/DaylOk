import Foundation

/// How a task stands relative to its plan, derived fresh on every read.
public enum TaskHealth: String, Sendable {
    case onTrack
    case dueSoon
    case overdue
    case delayed        // planned for an earlier day and still open
    case done

    public var isAttentionNeeded: Bool { self == .overdue || self == .delayed }
}

/// Ordering and health classification for tasks. Pure, and therefore the single
/// place where "what should I look at first" is defined.
public struct TaskScheduler: Sendable {
    private let timeSource: any TimeSource
    private let settings: AppSettings

    public init(timeSource: any TimeSource, settings: AppSettings) {
        self.timeSource = timeSource
        self.settings = settings
    }

    public func health(of task: WorkTask) -> TaskHealth {
        let now = timeSource.now
        let calendar = timeSource.calendar
        guard task.status.isOpen else { return .done }
        if task.isOverdue(at: now, calendar: calendar) { return .overdue }
        if task.isCarryOverCandidate(at: now, calendar: calendar) { return .delayed }
        if let dueAt = task.dueAt {
            let lead = TimeInterval(settings.deadlineLeadMinutes * 60)
            if dueAt.timeIntervalSince(now) <= lead { return .dueSoon }
        }
        return .onTrack
    }

    /// Active-list ordering: anything needing attention floats to the top,
    /// then priority, then the order the user arranged during planning.
    public func activeOrder(_ tasks: [WorkTask]) -> [WorkTask] {
        tasks.sorted { lhs, rhs in
            let lhsRank = attentionRank(lhs)
            let rhsRank = attentionRank(rhs)
            if lhsRank != rhsRank { return lhsRank > rhsRank }
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            if lhs.planOrder != rhs.planOrder { return lhs.planOrder < rhs.planOrder }
            switch (lhs.dueAt, rhs.dueAt) {
            case let (left?, right?) where left != right: return left < right
            case (nil, .some): return false
            case (.some, nil): return true
            default: return lhs.createdAt < rhs.createdAt
            }
        }
    }

    private func attentionRank(_ task: WorkTask) -> Int {
        var rank = 0
        if task.status.isActive { rank += 10_000 }
        switch health(of: task) {
        case .overdue: rank += 5_000
        case .delayed: rank += 4_000
        case .dueSoon: rank += 3_000
        case .onTrack, .done: break
        }
        rank += task.priority.schedulingWeight
        return rank
    }

    /// Tasks that must be explicitly resolved before the day can be closed —
    /// high and critical work is never dropped quietly.
    public func requiringResolution(_ tasks: [WorkTask]) -> [WorkTask] {
        tasks.filter { task in
            task.priority.requiresExplicitResolution
                && task.status.isOpen
                && health(of: task).isAttentionNeeded
        }
    }

    /// Lowest-value work to move first when a day is overloaded.
    public func reschedulingCandidates(_ tasks: [WorkTask]) -> [WorkTask] {
        tasks
            .filter { $0.status.isOpen && $0.priority.isFlexible }
            .sorted { $0.priority < $1.priority }
    }
}

import Foundation

/// How many tasks may be worked on at the same time (Strategy, injected into
/// `TaskService`).
///
/// Multitasking is allowed, but only up to `limit`. Starting one more is
/// refused until the user explicitly stops one of the running tasks; nothing
/// is ever paused behind their back.
///
/// The decision is a pure function of the running set, so the rule is tested
/// here in the domain; the service only enforces the result atomically.
public struct ConcurrencyPolicy: Hashable, Sendable {
    /// The default limit. Kept as a static so views can show it without an
    /// environment at hand.
    public static let maxRunningTasks = 2

    public static let `default` = ConcurrencyPolicy()

    /// How many tasks may run at once (always at least one).
    public let limit: Int

    public init(limit: Int = ConcurrencyPolicy.maxRunningTasks) {
        self.limit = max(1, limit)
    }

    /// What starting a task should do, given what is running right now.
    public enum StartDecision: Hashable, Sendable {
        /// The task already has an open session: nothing to do.
        case alreadyRunning
        /// Start the task, pausing `stopping` first when given.
        case start(stopping: TaskID?)
        /// Starting would exceed the limit; `running` are the tasks to choose from.
        case limitReached(running: [TaskID])
        /// The caller asked to stop a task that is not running. Nothing may change.
        case stoppingNotRunning(TaskID)
    }

    /// - Parameters:
    ///   - taskID: The task the user wants to start.
    ///   - running: Tasks with an open work session, oldest first.
    ///   - stopping: A running task the user chose to stop to make room.
    public func decide(starting taskID: TaskID, running: [TaskID], stopping: TaskID?) -> StartDecision {
        var seen = Set<TaskID>()
        let running = running.filter { seen.insert($0).inserted }
        if running.contains(taskID) { return .alreadyRunning }

        let stopping = stopping == taskID ? nil : stopping
        if let stopping, !running.contains(stopping) { return .stoppingNotRunning(stopping) }

        let remaining = running.count - (stopping == nil ? 0 : 1)
        guard remaining < limit else { return .limitReached(running: running) }
        return .start(stopping: stopping)
    }

    /// Whether one more task may start alongside `runningCount` others.
    public func canStart(runningCount: Int) -> Bool {
        runningCount < limit
    }
}

/// Thrown when starting a task would exceed the concurrency limit.
/// Carries the tasks that are running so the UI can offer to stop one of them.
///
/// Kept as its own type (rather than a `DomainError` case) so callers can
/// catch it by type and read `running` without pattern matching.
public struct RunningLimitReached: Error, LocalizedError, Sendable {
    public let limit: Int
    public let running: [WorkTask]

    public init(limit: Int, running: [WorkTask]) {
        self.limit = limit
        self.running = running
    }

    public var errorDescription: String? {
        let titles = running.map { "“\($0.title)”" }.joined(separator: " and ")
        return "At most \(limit) tasks can run at once. Stop \(titles.isEmpty ? "a running task" : "one of \(titles)") first."
    }
}

import Foundation
import Domain

/// Re-plans the notifications a task should have. Implemented by
/// `ReminderScheduler`; declared here so `TaskService` does not depend on the
/// notification stack.
public protocol ReminderPlanning: Sendable {
    func reschedule(for task: WorkTask) async
    func cancel(taskID: TaskID) async
    /// The day's plan changed (confirmed, or other working hours): re-plans
    /// the daily routine and that day's tasks.
    func planChanged(on day: EpochDay) async
}

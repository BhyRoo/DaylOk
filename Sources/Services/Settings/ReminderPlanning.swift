import Foundation
import Domain

/// Re-plans the notifications a task should have. Implemented by
/// `ReminderScheduler`; declared here so `TaskService` does not depend on the
/// notification stack.
public protocol ReminderPlanning: Sendable {
    func reschedule(for task: WorkTask) async
    func cancel(taskID: TaskID) async
}

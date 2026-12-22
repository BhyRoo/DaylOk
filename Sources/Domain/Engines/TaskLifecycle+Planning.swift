import Foundation

extension TaskLifecycle {
    /// Takes an open task off its day without destroying anything.
    ///
    /// A `.planned` task returns to the Backlog through the state machine (so the
    /// timeline records the status change); a task that is already being
    /// worked on keeps its status and only loses its day. Finished work stays
    /// on the day it was done.
    public func unplan(_ task: WorkTask, at now: Date) throws -> TaskMutation {
        guard task.status.isOpen else {
            throw DomainError.conflict("A \(task.status.title) task stays on the day it was finished.")
        }
        let previousDay = task.plannedDay
        var mutation = task.status == .planned
            ? try transition(task, to: .backlog, at: now, detail: "Removed from plan")
            : TaskMutation(task: task, events: [])

        mutation.task.plannedDay = nil
        mutation.task.scheduledStartMinutes = nil
        mutation.task.updatedAt = now

        let detail = previousDay.map { "Removed from plan for day \($0.value)" } ?? "Removed from plan"
        mutation.events.append(TaskEvent(taskID: task.id, kind: .rescheduled, at: now, detail: detail))
        return mutation
    }
}

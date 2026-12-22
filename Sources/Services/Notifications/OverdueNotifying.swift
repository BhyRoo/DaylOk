import Foundation
import Domain

/// Sends the "this has gone overdue" nudge. Implemented by
/// `ReminderScheduler`; declared as a protocol so `OverdueMonitor` does not
/// depend on the concrete notification stack.
public protocol OverdueNotifying: Sendable {
    /// Notifies about each task at most once per day, however often it is called.
    func notifyOverdue(_ tasks: [WorkTask]) async
}

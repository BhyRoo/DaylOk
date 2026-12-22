import SwiftUI
import Domain

/// Where the user is and what is presented on top of it.
///
/// Pure navigation state: no services, no I/O. `AppModel` forwards its
/// navigation properties here so existing `app.destination` call sites keep
/// working.
@MainActor
@Observable
public final class Router {
    public var destination: Destination = .dashboard
    public var selectedTaskID: TaskID?
    public var isQuickAddPresented = false
    public var isReviewPresented = false
    /// A start that was refused because the running limit is reached.
    /// RootView asks which running task to stop.
    public var pendingStart: PendingStart?

    public init() {}

    /// Shows `taskID` in the detail panel of `destination` (or the current page).
    public func show(_ taskID: TaskID, in destination: Destination? = nil) {
        if let destination { self.destination = destination }
        selectedTaskID = taskID
    }
}

/// A task waiting to start until the user stops one of the running ones.
public struct PendingStart: Identifiable, Sendable {
    public let taskID: TaskID
    public let title: String
    public let running: [WorkTask]
    public let limit: Int
    public var id: TaskID { taskID }
}

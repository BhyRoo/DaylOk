import Foundation

public typealias EventID = Identifier<TaskEvent>

/// Append-only activity record. Nothing in the app deletes task events —
/// rescheduling, carrying over and reopening all *add* to this timeline.
public struct TaskEvent: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case created
        case statusChanged
        case rescheduled
        case carriedOver
        case sessionStarted
        case sessionStopped
        case progressNote
        case delayRecorded
        case priorityChanged
        case reminderFired
        case generatedFromTemplate
        case movedToTrash
        case restoredFromTrash
    }

    public var id: EventID
    public var taskID: TaskID
    public var kind: Kind
    public var at: Date
    public var fromStatus: TaskStatus?
    public var toStatus: TaskStatus?
    public var detail: String?

    public init(
        id: EventID = EventID(),
        taskID: TaskID,
        kind: Kind,
        at: Date,
        fromStatus: TaskStatus? = nil,
        toStatus: TaskStatus? = nil,
        detail: String? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.kind = kind
        self.at = at
        self.fromStatus = fromStatus
        self.toStatus = toStatus
        self.detail = detail
    }
}

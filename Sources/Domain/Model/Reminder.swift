import Foundation

public typealias ReminderID = Identifier<Reminder>

public struct Reminder: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case taskStart
        /// The scheduled start passed and the task was not started.
        case missedStart
        /// A running task has used up its estimate.
        case overEstimate
        /// A timer still running after the working day.
        case leftRunning
        case meeting
        case beforeDeadline
        case overdue
        case custom
        case morningPlanning
        case dailyReview

        public var title: String {
            switch self {
            case .taskStart: "Start"
            case .missedStart: "Missed start"
            case .overEstimate: "Over estimate"
            case .leftRunning: "Left running"
            case .meeting: "Meeting"
            case .beforeDeadline: "Before deadline"
            case .overdue: "Overdue"
            case .custom: "Custom"
            case .morningPlanning: "Morning planning"
            case .dailyReview: "Daily review"
            }
        }
    }

    public var id: ReminderID
    public var taskID: TaskID?
    public var fireAt: Date
    public var kind: Kind
    public var deliveredAt: Date?

    public init(
        id: ReminderID = ReminderID(),
        taskID: TaskID? = nil,
        fireAt: Date,
        kind: Kind,
        deliveredAt: Date? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.fireAt = fireAt
        self.kind = kind
        self.deliveredAt = deliveredAt
    }
}

extension Reminder {
    private static let snoozePrefix = "snooze-"

    /// A reminder the user asked to see again later. One per task and kind,
    /// so snoozing twice moves the first snooze instead of adding another.
    public static func snooze(_ kind: Kind, taskID: TaskID?, until fireAt: Date) -> Reminder {
        Reminder(
            id: ReminderID(rawValue: "\(snoozePrefix)\(kind.rawValue)-\(taskID?.rawValue ?? "day")"),
            taskID: taskID,
            fireAt: fireAt,
            kind: kind
        )
    }

    public var isSnooze: Bool { id.rawValue.hasPrefix(Self.snoozePrefix) }

    /// The one overdue nudge a task gets on `day`.
    public static func overdueID(_ taskID: TaskID, on day: EpochDay) -> ReminderID {
        ReminderID(rawValue: "overdue-\(taskID.rawValue)-\(day.value)")
    }
}

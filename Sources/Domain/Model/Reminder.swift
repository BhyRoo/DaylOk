import Foundation

public typealias ReminderID = Identifier<Reminder>

public struct Reminder: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case taskStart
        case beforeDeadline
        case overdue
        case custom
        case morningPlanning
        case dailyReview

        public var title: String {
            switch self {
            case .taskStart: "Start"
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

import Foundation

public typealias ChecklistItemID = Identifier<ChecklistItem>

/// One small step of a task.
public struct ChecklistItem: Identifiable, Hashable, Codable, Sendable {
    public var id: ChecklistItemID
    public var taskID: TaskID
    public var title: String
    public var position: Int
    public var createdAt: Date
    /// `nil` while the step is still open.
    public var doneAt: Date?

    public var isDone: Bool { doneAt != nil }

    public init(
        id: ChecklistItemID = ChecklistItemID(), taskID: TaskID, title: String,
        position: Int = 0, createdAt: Date, doneAt: Date? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.title = title
        self.position = position
        self.createdAt = createdAt
        self.doneAt = doneAt
    }
}

extension Collection where Element == ChecklistItem {
    /// Share of finished steps in percent; `nil` without steps, so a task
    /// without a checklist keeps the progress set by hand.
    public var percentDone: Int? {
        isEmpty ? nil : Int((Double(count(where: \.isDone)) / Double(count) * 100).rounded())
    }
}

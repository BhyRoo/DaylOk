import Foundation

public typealias NoteID = Identifier<Note>

/// Work notes: progress notes attached to a task, and free-standing daily
/// summaries or blockers attached to a day.
public struct Note: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case progress
        case dailySummary
        case blocker
        case standalone

        public var title: String {
            switch self {
            case .progress: "Progress"
            case .dailySummary: "Daily summary"
            case .blocker: "Blocker"
            case .standalone: "Note"
            }
        }
    }

    public var id: NoteID
    public var taskID: TaskID?
    public var day: EpochDay
    public var kind: Kind
    public var body: String
    public var createdAt: Date

    public init(
        id: NoteID = NoteID(),
        taskID: TaskID? = nil,
        day: EpochDay,
        kind: Kind,
        body: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.taskID = taskID
        self.day = day
        self.kind = kind
        self.body = body
        self.createdAt = createdAt
    }
}

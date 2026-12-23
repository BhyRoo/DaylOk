import Foundation

public typealias ProjectID = Identifier<Project>

/// A goal that several tasks work towards.
public struct Project: Identifiable, Hashable, Codable, Sendable {
    public var id: ProjectID
    public var title: String
    public var details: String
    public var colorHex: String
    public var targetDay: EpochDay?
    public var createdAt: Date
    public var archivedAt: Date?

    public init(
        id: ProjectID = ProjectID(), title: String, details: String = "", colorHex: String = "#5E5CE6",
        targetDay: EpochDay? = nil, createdAt: Date, archivedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.details = details
        self.colorHex = colorHex
        self.targetDay = targetDay
        self.createdAt = createdAt
        self.archivedAt = archivedAt
    }
}

public struct ProjectProgress: Hashable, Sendable {
    public var done: Int
    public var total: Int
    /// Estimated minutes of the work still open.
    public var remainingMinutes: Int
    public var isLate: Bool

    public var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }

    /// Cancelled tasks are not part of the goal any more.
    public init(project: Project, tasks: [WorkTask], defaultEstimate: Int, today: EpochDay) {
        let counted = tasks.filter { $0.status != .cancelled }
        done = counted.count { $0.status == .completed }
        total = counted.count
        remainingMinutes = counted.filter(\.status.isOpen).reduce(0) { $0 + $1.plannedMinutes(default: defaultEstimate) }
        isLate = done < total && project.targetDay.map { $0 < today } ?? false
    }
}

import Foundation

public typealias TemplateID = Identifier<RecurrenceTemplate>

public enum TemplateSource: String, Codable, Sendable {
    case manual
    case recommended
}

/// A recurring task definition. Occurrences are materialised as ordinary tasks
/// so execution history and work notes live in one place.
public struct RecurrenceTemplate: Identifiable, Hashable, Codable, Sendable {
    public var id: TemplateID
    public var title: String
    public var details: String
    public var categoryID: CategoryID?
    public var priority: Priority
    public var estimatedMinutes: Int?
    public var rule: RecurrenceRule
    public var scheduledStartMinutes: Int?
    public var isActive: Bool
    public var source: TemplateSource
    /// Last day for which occurrences were generated — generation resumes here.
    public var lastGeneratedDay: EpochDay?
    public var createdAt: Date

    public init(
        id: TemplateID = TemplateID(),
        title: String,
        details: String = "",
        categoryID: CategoryID? = nil,
        priority: Priority = .medium,
        estimatedMinutes: Int? = nil,
        rule: RecurrenceRule,
        scheduledStartMinutes: Int? = nil,
        isActive: Bool = true,
        source: TemplateSource = .manual,
        lastGeneratedDay: EpochDay? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.details = details
        self.categoryID = categoryID
        self.priority = priority
        self.estimatedMinutes = estimatedMinutes
        self.rule = rule
        self.scheduledStartMinutes = scheduledStartMinutes
        self.isActive = isActive
        self.source = source
        self.lastGeneratedDay = lastGeneratedDay
        self.createdAt = createdAt
    }
}

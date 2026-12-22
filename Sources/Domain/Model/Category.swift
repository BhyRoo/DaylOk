import Foundation

public typealias CategoryID = Identifier<TaskCategory>

/// A configurable task type. Categories can be renamed, merged or archived;
/// deleting one never deletes the tasks that referenced it.
public struct TaskCategory: Identifiable, Hashable, Codable, Sendable {
    public var id: CategoryID
    public var name: String
    public var colorHex: String
    public var symbolName: String
    public var sortOrder: Int
    public var isArchived: Bool
    public var createdAt: Date

    public init(
        id: CategoryID = CategoryID(),
        name: String,
        colorHex: String = "#8E8E93",
        symbolName: String = "folder",
        sortOrder: Int = 0,
        isArchived: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.symbolName = symbolName
        self.sortOrder = sortOrder
        self.isArchived = isArchived
        self.createdAt = createdAt
    }
}

extension TaskCategory {
    /// Shipped defaults. Users may edit, merge or remove any of them.
    public static func defaults() -> [TaskCategory] {
        let specs: [(String, String, String)] = [
            ("Development", "#0A84FF", "chevron.left.forwardslash.chevron.right"),
            ("Infrastructure", "#5E5CE6", "server.rack"),
            ("DevOps", "#30B0C7", "arrow.triangle.2.circlepath"),
            ("Maintenance", "#FF9F0A", "wrench.and.screwdriver"),
            ("Monitoring", "#32D74B", "waveform.path.ecg"),
            ("Meeting", "#FF375F", "person.2"),
            ("Documentation", "#AC8E68", "doc.text"),
            ("Research", "#BF5AF2", "magnifyingglass"),
            ("Troubleshooting", "#FF453A", "ant"),
            ("Administration", "#8E8E93", "tray.full"),
            ("Personal", "#FFD60A", "house"),
            ("Other", "#98989D", "ellipsis.circle"),
        ]
        return specs.enumerated().map { index, spec in
            TaskCategory(name: spec.0, colorHex: spec.1, symbolName: spec.2, sortOrder: index)
        }
    }
}

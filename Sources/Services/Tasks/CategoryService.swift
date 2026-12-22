import Foundation
import Domain

/// Category management. Kept separate from `TaskService` because its rules are
/// about taxonomy, not about work.
public struct CategoryService: Sendable {
    private let categories: any CategoryRepository
    private let tasks: any TaskRepository
    private let timeSource: any TimeSource

    public init(categories: any CategoryRepository, tasks: any TaskRepository, timeSource: any TimeSource) {
        self.categories = categories
        self.tasks = tasks
        self.timeSource = timeSource
    }

    public func all(includeArchived: Bool = false) async throws -> [TaskCategory] {
        try await categories.all(includeArchived: includeArchived)
    }

    @discardableResult
    public func create(name: String, colorHex: String, symbolName: String) async throws -> TaskCategory {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DomainError.invalidInput("A category needs a name.") }
        let existing = try await categories.all(includeArchived: true)
        guard !existing.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw DomainError.conflict("A category called “\(trimmed)” already exists.")
        }
        let category = TaskCategory(
            name: trimmed,
            colorHex: colorHex,
            symbolName: symbolName,
            sortOrder: (existing.map(\.sortOrder).max() ?? 0) + 1,
            createdAt: timeSource.now
        )
        try await categories.save(category)
        return category
    }

    public func update(_ category: TaskCategory) async throws {
        let trimmed = category.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DomainError.invalidInput("A category needs a name.") }
        let existing = try await categories.all(includeArchived: true)
        guard !existing.contains(where: {
            $0.id != category.id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) else {
            throw DomainError.conflict("Another category is already called “\(trimmed)”.")
        }
        var updated = category
        updated.name = trimmed
        try await categories.save(updated)
    }

    /// Deleting a category is safe by construction: tasks keep a snapshot of
    /// the name and simply become uncategorised.
    public func delete(_ id: CategoryID) async throws {
        try await categories.delete(id: id)
    }

    public func merge(_ source: CategoryID, into destination: CategoryID) async throws {
        try await categories.merge(source: source, into: destination)
    }

    public func setArchived(_ id: CategoryID, archived: Bool) async throws {
        guard var category = try await categories.category(id: id) else { return }
        category.isArchived = archived
        try await categories.save(category)
    }

    public func usageCount(_ id: CategoryID) async throws -> Int {
        try await tasks.count(matching: TaskQuery(categoryIDs: [id]))
    }

    public func reorder(_ orderedIDs: [CategoryID]) async throws {
        for (index, id) in orderedIDs.enumerated() {
            guard var category = try await categories.category(id: id), category.sortOrder != index else { continue }
            category.sortOrder = index
            try await categories.save(category)
        }
    }
}

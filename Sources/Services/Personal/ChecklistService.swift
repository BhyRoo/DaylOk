import Foundation
import Domain

/// The steps inside a task. While a task has steps, its progress follows them.
public struct ChecklistService: Sendable {
    let checklists: any ChecklistRepository
    let tasks: any TaskRepository
    let writer: any PersistenceWriting
    let timeSource: any TimeSource

    public func items(for taskID: TaskID) async throws -> [ChecklistItem] {
        try await checklists.items(taskID: taskID)
    }

    /// Adds one step per non-empty line, so a pasted list becomes many steps.
    public func add(_ text: String, to taskID: TaskID) async throws {
        let titles = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !titles.isEmpty else { return }
        try await change(taskID) { items, now in
            items += titles.enumerated().map { offset, title in
                ChecklistItem(taskID: taskID, title: title, position: items.count + offset, createdAt: now)
            }
        }
    }

    public func setDone(_ isDone: Bool, item: ChecklistItem) async throws {
        try await change(item.taskID) { items, now in
            guard let index = items.firstIndex(where: { $0.id == item.id }), items[index].isDone != isDone else { return }
            items[index].doneAt = isDone ? now : nil
        }
    }

    /// An empty title removes the step.
    public func rename(_ item: ChecklistItem, to title: String) async throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        try await change(item.taskID) { items, _ in
            guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
            if title.isEmpty { items.remove(at: index) } else { items[index].title = title }
        }
    }

    /// Moves a step to `target`'s place.
    public func move(_ id: ChecklistItemID, to target: ChecklistItemID, in taskID: TaskID) async throws {
        try await change(taskID) { items, _ in
            guard id != target, let from = items.firstIndex(where: { $0.id == id }),
                  let to = items.firstIndex(where: { $0.id == target }) else { return }
            items.insert(items.remove(at: from), at: to)
        }
    }

    public func delete(_ item: ChecklistItem) async throws {
        try await change(item.taskID) { items, _ in items.removeAll { $0.id == item.id } }
    }

    private func change(_ taskID: TaskID, _ body: (inout [ChecklistItem], Date) -> Void) async throws {
        guard var task = try await tasks.task(id: taskID) else {
            throw DomainError.notFound(entity: "Task", id: taskID.rawValue)
        }
        guard !task.isTrashed, task.status.isOpen else {
            throw DomainError.conflict("Reopen “\(task.title)” to change its checklist.")
        }
        let now = timeSource.now
        let before = try await checklists.items(taskID: taskID)
        var after = before
        body(&after, now)
        for index in after.indices { after[index].position = index }
        guard after != before else { return }

        let kept = Set(after.map(\.id))
        var changes = ChangeSet()
        changes.checklist = after.filter { !before.contains($0) }
        changes.deletedChecklistIDs = before.map(\.id).filter { !kept.contains($0) }
        // The last step gone: the slider is back, starting where it was.
        if let percent = after.percentDone, percent != task.completionPercent {
            task.completionPercent = percent
            task.updatedAt = now
            changes.tasks = [task]
        }
        try await writer.commit(changes)
    }
}

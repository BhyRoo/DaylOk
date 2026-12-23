import Foundation
import Domain

public struct SearchResults: Sendable {
    public struct NoteHit: Identifiable, Sendable {
        public var id: NoteID { note.id }
        public var note: Note
        /// The task the note belongs to.
        public var task: WorkTask
    }

    public var tasks: [WorkTask] = []
    public var notes: [NoteHit] = []

    public var isEmpty: Bool { tasks.isEmpty && notes.isEmpty }

    public init() {}
}

extension AppEnvironment {
    /// Finds tasks and work notes for ⌘K: open work first, title matches
    /// before matches in the details.
    public func search(_ text: String, limit: Int = 12) async throws -> SearchResults {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var results = SearchResults()
        guard !text.isEmpty else { return results }
        func rank(_ task: WorkTask) -> Int {
            (task.status.isOpen ? 0 : 2) + (task.title.localizedCaseInsensitiveContains(text) ? 0 : 1)
        }
        let found = try await stack.tasks.tasks(matching: TaskQuery(searchText: text, sort: .updatedAt, ascending: false))
        results.tasks = Array(found.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .prefix(limit).map(\.element))
        let notes = try await stack.notes.search(text, limit: limit)
        let owners = Dictionary(
            try await stack.tasks.tasks(ids: notes.compactMap(\.taskID)).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        results.notes = notes.compactMap { note in
            note.taskID.flatMap { owners[$0] }.map { SearchResults.NoteHit(note: note, task: $0) }
        }
        return results
    }
}

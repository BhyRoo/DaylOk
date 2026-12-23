import Foundation
import os
import Domain

/// File-level backup/restore plus a portable JSON archive.
///
/// Neither operation ever leaves the live database half-written:
/// - a backup is a `VACUUM INTO` snapshot written to a temporary file and
///   only then moved over the destination;
/// - a restore copies the chosen file aside, proves it is a healthy database
///   this app can migrate, and only then copies it into the live connection
///   inside one transaction. The connection stays open, so the stores keep
///   working; callers should reload whatever they show.
public struct BackupService: Sendable {
    private static let logger = Logger(subsystem: "com.kynora.app", category: "backup")
    private let stack: DatabaseStack
    private let databaseURL: URL

    public init(stack: DatabaseStack, databaseURL: URL) {
        self.stack = stack
        self.databaseURL = databaseURL
    }

    // MARK: - SQLite backup / restore

    public func backup(to destination: URL) async throws {
        let fileManager = FileManager.default
        let scratch = try Self.scratchDirectory(near: destination)
        defer { try? fileManager.removeItem(at: scratch) }

        let snapshot = scratch.appendingPathComponent("snapshot.sqlite")
        try await stack.database.snapshot(to: snapshot.path)
        _ = try await Self.inspect(snapshot)

        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: snapshot)
        } else {
            try fileManager.moveItem(at: snapshot, to: destination)
        }
        Self.logger.info("Backup written")
    }

    /// Replaces the live database's contents with the backup at `source`.
    ///
    /// Throws — leaving the live database untouched — when the file is not a
    /// SQLite database, fails `integrity_check`, or was written by a newer
    /// version of the app. Older backups are migrated after the restore.
    public func restore(from source: URL) async throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: source.path) else {
            throw DomainError.invalidInput("Backup file not found.")
        }
        let scratch = try Self.scratchDirectory(near: databaseURL)
        defer { try? fileManager.removeItem(at: scratch) }

        // Work on a private copy so what is validated is exactly what is restored.
        let candidate = scratch.appendingPathComponent("restore.sqlite")
        try fileManager.copyItem(at: source, to: candidate)
        let version = try await Self.inspect(candidate)
        guard version >= 1 else {
            throw DomainError.invalidInput("That file is not a Kynora backup.")
        }

        try await stack.database.replaceContents(withDatabaseAt: candidate.path)
        try await Migrator().migrate(stack.database)
        Self.logger.info("Backup restored (schema version \(version))")
    }

    /// Opens `url` as a database and returns its schema version, throwing
    /// unless it is intact and not newer than this app understands.
    private static func inspect(_ url: URL) async throws -> Int {
        let database: SQLiteDatabase
        do {
            database = try SQLiteDatabase(path: url.path, create: false)
        } catch {
            throw DomainError.invalidInput("That file is not a Kynora backup.")
        }
        // Closing checkpoints the WAL back into the file and removes it, so
        // every path below closes explicitly before returning or throwing.
        let healthy: Bool
        let version: Int
        do {
            healthy = try await database.integrityCheck()
            version = try await database.userVersion()
        } catch {
            await database.close()
            throw DomainError.invalidInput("That file is not a Kynora backup.")
        }
        await database.close()
        guard healthy else {
            throw DomainError.invalidInput("The backup is damaged (integrity check failed).")
        }
        guard version <= Migrator().latestVersion else {
            throw DomainError.invalidInput("The backup was made by a newer version of Kynora.")
        }
        return version
    }

    /// A private directory on the same volume as `url`, so the final move or
    /// replace is a rename rather than a copy.
    private static func scratchDirectory(near url: URL) throws -> URL {
        let fileManager = FileManager.default
        if let directory = try? fileManager.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: url,
            create: true
        ) {
            return directory
        }
        let fallback = fileManager.temporaryDirectory.appendingPathComponent("kynora-\(UUID().uuidString)")
        try fileManager.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    // MARK: - JSON archive

    /// Version written by `exportArchive`. Version 1 archives (tasks, sessions,
    /// events, notes, plans, templates, categories only) are still accepted.
    public static let archiveVersion = 2

    public struct Archive: Codable, Sendable, Equatable {
        public struct Decision: Codable, Sendable, Hashable {
            public var signature: String
            public var decision: RecommendationDecision
            public var decidedAt: Date
        }

        public var version: Int
        public var exportedAt: Date
        public var categories: [TaskCategory]
        public var tasks: [WorkTask]
        public var sessions: [WorkSession]
        public var events: [TaskEvent]
        public var notes: [Note]
        public var plans: [DailyPlan]
        public var templates: [RecurrenceTemplate]
        // Added in version 2.
        public var reminders: [Reminder]
        public var attachments: [TaskAttachment]
        public var settings: AppSettings?
        public var decisions: [Decision]
        // Added later; missing in older archives.
        public var checklist: [ChecklistItem] = []
        public var habits: [Habit] = []
        public var habitChecks: [HabitCheck] = []
        public var projects: [Project] = []

        enum CodingKeys: String, CodingKey {
            case version, exportedAt, categories, tasks, sessions, events, notes, plans, templates
            case reminders, attachments, settings, decisions
            case checklist, habits, habitChecks, projects
        }

        public init(
            version: Int,
            exportedAt: Date,
            categories: [TaskCategory],
            tasks: [WorkTask],
            sessions: [WorkSession],
            events: [TaskEvent],
            notes: [Note],
            plans: [DailyPlan],
            templates: [RecurrenceTemplate],
            reminders: [Reminder] = [],
            attachments: [TaskAttachment] = [],
            settings: AppSettings? = nil,
            decisions: [Decision] = []
        ) {
            self.version = version
            self.exportedAt = exportedAt
            self.categories = categories
            self.tasks = tasks
            self.sessions = sessions
            self.events = events
            self.notes = notes
            self.plans = plans
            self.templates = templates
            self.reminders = reminders
            self.attachments = attachments
            self.settings = settings
            self.decisions = decisions
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            exportedAt = try container.decode(Date.self, forKey: .exportedAt)
            categories = try container.decodeIfPresent([TaskCategory].self, forKey: .categories) ?? []
            tasks = try container.decodeIfPresent([WorkTask].self, forKey: .tasks) ?? []
            sessions = try container.decodeIfPresent([WorkSession].self, forKey: .sessions) ?? []
            events = try container.decodeIfPresent([TaskEvent].self, forKey: .events) ?? []
            notes = try container.decodeIfPresent([Note].self, forKey: .notes) ?? []
            plans = try container.decodeIfPresent([DailyPlan].self, forKey: .plans) ?? []
            templates = try container.decodeIfPresent([RecurrenceTemplate].self, forKey: .templates) ?? []
            reminders = try container.decodeIfPresent([Reminder].self, forKey: .reminders) ?? []
            attachments = try container.decodeIfPresent([TaskAttachment].self, forKey: .attachments) ?? []
            settings = try container.decodeIfPresent(AppSettings.self, forKey: .settings)
            decisions = try container.decodeIfPresent([Decision].self, forKey: .decisions) ?? []
            checklist = try container.decodeIfPresent([ChecklistItem].self, forKey: .checklist) ?? []
            habits = try container.decodeIfPresent([Habit].self, forKey: .habits) ?? []
            habitChecks = try container.decodeIfPresent([HabitCheck].self, forKey: .habitChecks) ?? []
            projects = try container.decodeIfPresent([Project].self, forKey: .projects) ?? []
        }
    }

    public func exportArchive() async throws -> Data {
        let database = stack.database
        let tasks = try await TaskStore.fetch(database, "ORDER BY created_at, id")
        let templates = try await TemplateStore.fetchSkippingInvalid(
            database, "ORDER BY created_at, id", logger: Self.logger
        )
        let decisionRows = try await database.query(
            "SELECT signature, decision, decided_at FROM recommendation_decisions ORDER BY signature;"
        )
        let decisions = decisionRows.compactMap { row -> Archive.Decision? in
            guard let signature = row.string("signature"),
                  let decision = row.value("decision", as: RecommendationDecision.self)
            else { return nil }
            return Archive.Decision(signature: signature, decision: decision, decidedAt: row.date("decided_at") ?? Date())
        }

        var archive = Archive(
            version: Self.archiveVersion,
            exportedAt: Date(),
            categories: try await CategoryStore.fetch(database, "ORDER BY sort_order, id"),
            tasks: tasks,
            sessions: try await SessionStore.fetch(database, "ORDER BY started_at, id"),
            events: try await EventStore.fetch(database, "ORDER BY at, id"),
            notes: try await NoteStore.fetch(database, "ORDER BY day, created_at, id"),
            plans: try await PlanStore.fetch(database, "ORDER BY day"),
            templates: templates,
            reminders: try await ReminderStore.fetch(database, "ORDER BY fire_at, id"),
            attachments: try await AttachmentStore.fetch(database, "ORDER BY created_at, id"),
            settings: try await stack.settings.load(),
            decisions: decisions
        )
        archive.checklist = try await ChecklistStore.fetch(database, "ORDER BY task_id, position, id")
        archive.habits = try await HabitStore.fetch(database, "ORDER BY position, id")
        archive.habitChecks = try await HabitCheckTable.fetch(database, "ORDER BY day, habit_id")
        archive.projects = try await ProjectStore.fetch(database, "ORDER BY created_at, id")
        return try Self.encodeArchive(archive)
    }

    /// Merges an archive into the current database in a single transaction:
    /// either everything lands or nothing does. Existing rows with the same id
    /// are updated; nothing is deleted.
    public func importArchive(_ data: Data) async throws {
        let archive: Archive
        do {
            archive = try Self.decodeArchive(data)
        } catch {
            throw DomainError.invalidInput("That file is not a Kynora archive.")
        }
        guard (1...Self.archiveVersion).contains(archive.version) else {
            throw DomainError.invalidInput(
                "This archive (version \(archive.version)) was made by a newer version of Kynora."
            )
        }
        let statements = try await importStatements(for: archive)
        try await stack.database.executeBatch(statements)
        Self.logger.info("Imported archive with \(archive.tasks.count) task(s)")
    }

    private func importStatements(for archive: Archive) async throws -> [Statement] {
        let database = stack.database

        // Category names are unique. When an archive carries a category that
        // already exists here under a different id, reuse the local one and
        // repoint the imported records at it rather than failing the import.
        let existingCategories = try await CategoryStore.fetch(database)
        var categoryMap: [CategoryID: CategoryID] = [:]
        var newCategories: [TaskCategory] = []
        for category in archive.categories {
            if let match = existingCategories.first(where: {
                $0.id == category.id || $0.name.caseInsensitiveCompare(category.name) == .orderedSame
            }) {
                categoryMap[category.id] = match.id
            } else if !newCategories.contains(where: { $0.name.caseInsensitiveCompare(category.name) == .orderedSame }) {
                newCategories.append(category)
                categoryMap[category.id] = category.id
            }
        }
        for category in existingCategories where categoryMap[category.id] == nil {
            categoryMap[category.id] = category.id
        }
        // Unknown category ids are dropped (the task keeps its name snapshot)
        // instead of failing the import on a foreign-key violation.
        func resolve(_ id: CategoryID?) -> CategoryID? { id.flatMap { categoryMap[$0] } }

        let templateIDs = Set(archive.templates.map(\.id))
            .union(try await existingIDs(TemplateStore.self, archive.tasks.compactMap(\.templateID)))
        let templates = archive.templates.map { template -> RecurrenceTemplate in
            var copy = template
            copy.categoryID = resolve(template.categoryID)
            return copy
        }
        let projectIDs = Set(archive.projects.map(\.id))
            .union(try await existingIDs(ProjectStore.self, archive.tasks.compactMap(\.projectID)))
        let tasks = archive.tasks.map { task -> WorkTask in
            var copy = task
            if let projectID = task.projectID, !projectIDs.contains(projectID) { copy.projectID = nil }
            copy.categoryID = resolve(task.categoryID)
            if let templateID = task.templateID, !templateIDs.contains(templateID) {
                copy.templateID = nil
            }
            return copy
        }

        // Child rows must reference a task that exists after the import.
        let referenced = archive.sessions.map(\.taskID) + archive.attachments.map(\.taskID)
            + archive.reminders.compactMap(\.taskID) + archive.checklist.map(\.taskID)
        let taskIDs = Set(tasks.map(\.id)).union(try await existingIDs(TaskStore.self, referenced))
        func known(_ id: TaskID?) -> Bool { id.map(taskIDs.contains) ?? true }

        var statements: [Statement] = []
        statements += newCategories.map(CategoryStore.upsert)
        statements += try templates.map(TemplateStore.upsert)
        statements += try archive.projects.map(ProjectStore.upsertStatement)
        statements += try tasks.map(TaskStore.upsert)
        statements += archive.events.map(EventStore.insert)
        statements += archive.sessions.filter { known($0.taskID) }.map(SessionStore.upsert)
        statements += archive.notes.map(NoteStore.upsert)
        statements += archive.plans.map(PlanStore.upsert)
        statements += archive.reminders.filter { known($0.taskID) }.map(ReminderStore.upsert)
        statements += archive.attachments.filter { known($0.taskID) }.map(AttachmentStore.upsert)
        statements += archive.decisions.map {
            Statement(
                """
                INSERT INTO recommendation_decisions (signature, decision, decided_at) VALUES (?,?,?)
                ON CONFLICT(signature) DO UPDATE SET decision = excluded.decision, decided_at = excluded.decided_at;
                """,
                [.text($0.signature), .text($0.decision.rawValue), .date($0.decidedAt)]
            )
        }
        statements += try archive.checklist.filter { known($0.taskID) }.map(ChecklistStore.upsertStatement)
        let habitIDs = Set(archive.habits.map(\.id)).union(try await existingIDs(HabitStore.self, archive.habitChecks.map(\.habitID)))
        statements += try archive.habits.map(HabitStore.upsertStatement)
        statements += try archive.habitChecks.filter { habitIDs.contains($0.habitID) }.map(HabitCheckTable.upsertStatement)
        if let settings = archive.settings {
            statements.append(try SettingsStore.upsert(settings))
        }
        return statements
    }

    /// Which of `ids` already exist locally in the mapping's table.
    private func existingIDs<Mapping: TableMapping, Subject>(
        _ mapping: Mapping.Type,
        _ ids: [Identifier<Subject>]
    ) async throws -> Set<Identifier<Subject>> {
        var found = Set<Identifier<Subject>>()
        for chunk in Array(Set(ids.map(\.rawValue))).chunked(into: 500) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = try await stack.database.query(
                "SELECT id FROM \(Mapping.table) WHERE id IN (\(placeholders));",
                chunk.map { SQLValue.text($0) }
            )
            for row in rows { if let id = row.string("id") { found.insert(Identifier(rawValue: id)) } }
        }
        return found
    }

    // MARK: - Coding

    /// Serialises an archive. Dates are written as seconds since 1970 — the
    /// same `Double` SQLite stores — so a round trip is lossless.
    public static func encodeArchive(_ archive: Archive) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(archive)
    }

    /// Parses an archive, accepting both numeric dates and the ISO 8601
    /// strings written by version 1 archives.
    public static func decodeArchive(_ data: Data) throws -> Archive {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: seconds)
            }
            let text = try container.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle().parse(text) {
                return date
            }
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date: \(text)")
        }
        return try decoder.decode(Archive.self, from: data)
    }
}

import Foundation
import os
import Domain

/// Owns recurring work: mining recommendations from history, turning approved
/// ones into templates, and materialising occurrences as real tasks.
public struct RecurringService: Sendable {
    private let logger = Logger(subsystem: "com.kynora.app", category: "recurring")
    private let tasks: any TaskRepository
    private let templates: any TemplateRepository
    private let categories: any CategoryRepository
    private let writer: any PersistenceWriting
    private let reminders: any ReminderPlanning
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding

    public init(
        tasks: any TaskRepository,
        templates: any TemplateRepository,
        categories: any CategoryRepository,
        writer: any PersistenceWriting,
        reminders: any ReminderPlanning,
        timeSource: any TimeSource,
        settings: any SettingsProviding
    ) {
        self.tasks = tasks
        self.templates = templates
        self.categories = categories
        self.writer = writer
        self.reminders = reminders
        self.timeSource = timeSource
        self.settings = settings
    }

    private var calendar: Calendar { timeSource.calendar }

    // MARK: - Recommendations

    /// Patterns found in the user's own history that are not yet recurring.
    public func recommendations() async throws -> [RecurrenceRecommendation] {
        let current = settings.current
        let windowStart = timeSource.today.adding(days: -current.recommendationWindowDays)
        let history = try await tasks.tasks(
            matching: TaskQuery(sort: .createdAt, ascending: false, limit: 2_000)
        )
        .filter { task in
            // Only work that was actually done or scheduled inside the window.
            let day = task.completedAt.map(timeSource.epochDay) ?? task.plannedDay ?? timeSource.epochDay(task.createdAt)
            return day >= windowStart
        }

        let engine = RecommendationEngine(settings: current, calendar: calendar)
        return engine.recommendations(
            history: history,
            existingTemplates: try await templates.all(includeInactive: false),
            decisions: try await templates.decisions(),
            now: timeSource.now
        )
    }

    /// Approving a recommendation is what turns it into a recurring task —
    /// the engine never does this on its own.
    @discardableResult
    public func accept(_ recommendation: RecurrenceRecommendation) async throws -> RecurrenceTemplate {
        let template = RecurrenceTemplate(
            title: recommendation.representativeTitle,
            categoryID: recommendation.categoryID,
            priority: recommendation.suggestedPriority,
            estimatedMinutes: recommendation.suggestedEstimateMinutes,
            rule: try recommendation.rule.validated(),
            scheduledStartMinutes: recommendation.suggestedStartMinutes,
            source: .recommended,
            lastGeneratedDay: timeSource.today.adding(days: -1),
            createdAt: timeSource.now
        )
        try await templates.save(template)
        try await templates.recordDecision(
            signature: recommendation.signature,
            decision: .accepted,
            at: timeSource.now
        )
        try await generateOccurrences()
        logger.info("Accepted recurrence recommendation: \(recommendation.rule.title, privacy: .public)")
        return template
    }

    public func dismiss(_ recommendation: RecurrenceRecommendation) async throws {
        try await templates.recordDecision(
            signature: recommendation.signature,
            decision: .dismissed,
            at: timeSource.now
        )
    }

    // MARK: - Templates

    public func allTemplates(includeInactive: Bool = true) async throws -> [RecurrenceTemplate] {
        try await templates.all(includeInactive: includeInactive)
    }

    @discardableResult
    public func createTemplate(
        title: String,
        categoryID: CategoryID?,
        priority: Priority,
        estimatedMinutes: Int?,
        rule: RecurrenceRule,
        startMinutes: Int?
    ) async throws -> RecurrenceTemplate {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DomainError.invalidInput("A recurring task needs a title.") }
        let template = RecurrenceTemplate(
            title: trimmed,
            categoryID: categoryID,
            priority: priority,
            estimatedMinutes: estimatedMinutes,
            rule: try rule.validated(),
            scheduledStartMinutes: startMinutes,
            source: .manual,
            lastGeneratedDay: timeSource.today.adding(days: -1),
            createdAt: timeSource.now
        )
        try await templates.save(template)
        try await generateOccurrences()
        return template
    }

    public func update(_ template: RecurrenceTemplate) async throws {
        try await templates.save(template)
        try await generateOccurrences()
    }

    public func setActive(_ templateID: TemplateID, isActive: Bool) async throws {
        guard var template = try await templates.template(id: templateID) else { return }
        template.isActive = isActive
        try await templates.save(template)
        if isActive { try await generateOccurrences() }
    }

    /// Deleting a template leaves generated history alone; only future,
    /// untouched occurrences are withdrawn.
    public func delete(_ templateID: TemplateID, removeFutureOccurrences: Bool) async throws {
        if removeFutureOccurrences {
            let today = timeSource.today
            let future = try await tasks.tasks(matching: TaskQuery(templateID: templateID)).filter { task in
                guard task.status == .planned || task.status == .backlog, let day = task.plannedDay else { return false }
                return day > today
            }
            // Withdraw the notifications while the reminder rows still exist;
            // deleting the task cascades them away.
            for task in future { await reminders.cancel(taskID: task.id) }
            if !future.isEmpty {
                try await writer.commit(ChangeSet(deletedTaskIDs: future.map(\.id)))
            }
        }
        try await templates.delete(id: templateID)
    }

    // MARK: - Occurrence generation

    /// Materialises occurrences for every active template up to the horizon.
    ///
    /// Idempotent in two layers: generation resumes from `lastGeneratedDay`,
    /// and each occurrence carries a unique key so a repeat run (or a restore
    /// from backup) can never create a duplicate task.
    @discardableResult
    public func generateOccurrences(horizonDays: Int? = nil) async throws -> Int {
        let current = settings.current
        let horizon = timeSource.today.adding(days: horizonDays ?? current.recurringGenerationHorizonDays)
        let engine = RecurrenceEngine(calendar: calendar)
        var created: [WorkTask] = []
        var events: [TaskEvent] = []
        var updatedTemplates: [RecurrenceTemplate] = []

        for var template in try await templates.all(includeInactive: false) {
            let anchor = template.lastGeneratedDay.map { $0.adding(days: 1) }
                ?? timeSource.epochDay(template.createdAt)
            let start = max(anchor, timeSource.today)
            guard start <= horizon else { continue }

            let existingKeys = try await tasks.occurrenceKeys(templateID: template.id)
            let days = engine.occurrences(
                rule: template.rule,
                anchor: timeSource.epochDay(template.createdAt),
                in: start.value...horizon.value
            )

            for day in days {
                let key = String(day.value)
                guard !existingKeys.contains(key) else { continue }
                let task = WorkTask(
                    title: template.title,
                    details: template.details,
                    categoryID: template.categoryID,
                    categoryNameSnapshot: try await categoryName(template.categoryID),
                    priority: template.priority,
                    status: .planned,
                    plannedDay: day,
                    scheduledStartMinutes: template.scheduledStartMinutes,
                    estimatedMinutes: template.estimatedMinutes,
                    recurrence: template.rule,
                    templateID: template.id,
                    occurrenceKey: key,
                    createdAt: timeSource.now,
                    updatedAt: timeSource.now
                )
                created.append(task)
                events.append(
                    TaskEvent(
                        taskID: task.id,
                        kind: .generatedFromTemplate,
                        at: timeSource.now,
                        toStatus: .planned,
                        detail: template.rule.title
                    )
                )
            }

            if template.lastGeneratedDay != horizon {
                template.lastGeneratedDay = horizon
                updatedTemplates.append(template)
            }
        }

        guard !created.isEmpty || !updatedTemplates.isEmpty else { return 0 }
        try await writer.commit(tasks: created, events: events, templates: updatedTemplates)
        for task in created { await reminders.reschedule(for: task) }
        if !created.isEmpty {
            logger.info("Generated \(created.count) recurring occurrence(s)")
        }
        return created.count
    }

    private func categoryName(_ id: CategoryID?) async throws -> String? {
        guard let id else { return nil }
        return try await categories.category(id: id)?.name
    }
}

import Foundation
import Testing
@testable import Domain

@Suite("Quick capture")
struct CaptureTests {
    private let calendar = Fixture.calendar()

    @Test("A plain title is left exactly as typed")
    func plainTitle() {
        let parser = NaturalInputParser(calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar)
        let parsed = parser.parse("Check PostgreSQL replication status", now: now)
        #expect(parsed.title == "Check PostgreSQL replication status")
        #expect(!parsed.hasAnyHint)
    }

    @Test("Priority, duration, day, time and recurrence are parsed out of one line")
    func richInput() {
        let parser = NaturalInputParser(calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar) // Monday
        let parsed = parser.parse("Deploy payment service !high ~90m tomorrow at 14:30", now: now)

        #expect(parsed.title == "Deploy payment service")
        #expect(parsed.priority == .high)
        #expect(parsed.estimateMinutes == 90)
        #expect(parsed.plannedDay == calendar.epochDay(for: now).adding(days: 1))
        #expect(parsed.startMinutes == 14 * 60 + 30)
    }

    @Test("Duration shorthand understands hours, minutes and both together")
    func durations() {
        let parser = NaturalInputParser(calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar)
        #expect(parser.parse("Task ~2h", now: now).estimateMinutes == 120)
        #expect(parser.parse("Task ~45m", now: now).estimateMinutes == 45)
        #expect(parser.parse("Task ~1h30m", now: now).estimateMinutes == 90)
        #expect(parser.parse("Task 20min", now: now).estimateMinutes == 20)
        // A number that is not a duration stays in the title.
        #expect(parser.parse("Upgrade to Postgres 16", now: now).title == "Upgrade to Postgres 16")
    }

    @Test("Recurrence phrases map to rules")
    func recurrencePhrases() {
        let parser = NaturalInputParser(calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar) // Monday
        #expect(parser.parse("Log review every weekday", now: now).recurrence == .weekdays)
        #expect(parser.parse("Standup every day", now: now).recurrence == .daily(interval: 1))
        #expect(parser.parse("Backup check every 3 days", now: now).recurrence == .everyNDays(3))
        if case let .weekly(_, days)? = parser.parse("Retro every friday", now: now).recurrence {
            #expect(days == [.friday])
        } else {
            Issue.record("Expected a weekly rule")
        }
    }

    @Test("“by friday” sets a deadline without losing the title")
    func deadlines() {
        let parser = NaturalInputParser(calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar) // Monday
        let parsed = parser.parse("Submit incident report by friday", now: now)
        #expect(parsed.title == "Submit incident report")
        let due = try? #require(parsed.dueDate)
        #expect(due.map { calendar.epochDay(for: $0) } == calendar.epochDay(for: now).adding(days: 4))
    }

    @Test("Suggestions come from the user's own history before any heuristic")
    func historyBeatsHeuristics() {
        let categories = TaskCategory.defaults()
        let development = categories.first { $0.name == "Development" }!
        let engine = TaskSuggestionEngine(settings: .default, calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar)

        // The wording looks like Infrastructure, but history says Development.
        let history = (1...3).map { index -> WorkTask in
            var task = Fixture.task("Database migration script", priority: .high, estimate: 90)
            task.categoryID = development.id
            task.createdAt = now.addingTimeInterval(TimeInterval(-index * 86_400))
            return task
        }

        let suggestion = engine.suggest(
            input: "Database migration script",
            history: history,
            categories: categories,
            now: now
        )
        #expect(suggestion.categoryID == development.id)
        #expect(suggestion.priority == .high)
        #expect(suggestion.estimateMinutes == 90)
        #expect(!suggestion.rationale.isEmpty)
    }

    @Test("Without history, wording picks a sensible category and defaults apply")
    func keywordFallback() {
        let categories = TaskCategory.defaults()
        let engine = TaskSuggestionEngine(settings: .default, calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar)

        let infra = engine.suggest(
            input: "Check PostgreSQL replication status",
            history: [],
            categories: categories,
            now: now
        )
        #expect(categories.first { $0.id == infra.categoryID }?.name == "Infrastructure")
        #expect(infra.priority == .medium)
        #expect(infra.estimateMinutes == AppSettings.default.defaultEstimateMinutes)
        // No history means no invented recurrence.
        #expect(infra.recurrence == nil)

        let meeting = engine.suggest(input: "Sprint planning meeting", history: [], categories: categories, now: now)
        #expect(categories.first { $0.id == meeting.categoryID }?.name == "Meeting")
    }

    @Test("What the user typed always wins over what history suggests")
    func explicitInputWins() {
        let categories = TaskCategory.defaults()
        let engine = TaskSuggestionEngine(settings: .default, calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar)
        let history = [Fixture.task("Deploy service", priority: .low, estimate: 15)]

        let suggestion = engine.suggest(
            input: "Deploy service !critical ~2h #devops",
            history: history,
            categories: categories,
            now: now
        )
        #expect(suggestion.priority == .critical)
        #expect(suggestion.estimateMinutes == 120)
        #expect(categories.first { $0.id == suggestion.categoryID }?.name == "DevOps")
    }

    @Test("A recurrence is only suggested when a mined pattern backs it")
    func recurrenceFromEvidenceOnly() {
        let engine = TaskSuggestionEngine(settings: .default, calendar: calendar)
        let now = Fixture.date("2026-03-02 09:00", calendar: calendar)
        let recommendation = RecurrenceRecommendation(
            signature: TitleSignature.make(from: "Database health check"),
            representativeTitle: "Database health check",
            categoryID: nil,
            suggestedPriority: .medium,
            suggestedEstimateMinutes: 15,
            suggestedStartMinutes: nil,
            rule: .weekdays,
            confidence: 0.95,
            occurrenceCount: 15,
            observedDays: [],
            evidence: "Recorded on 15 of the last 15 weekdays."
        )

        let matched = engine.suggest(
            input: "Database health check",
            history: [],
            categories: TaskCategory.defaults(),
            recommendations: [recommendation],
            now: now
        )
        #expect(matched.recurrence == .weekdays)

        let unmatched = engine.suggest(
            input: "Something else entirely",
            history: [],
            categories: TaskCategory.defaults(),
            recommendations: [recommendation],
            now: now
        )
        #expect(unmatched.recurrence == nil)
    }
}

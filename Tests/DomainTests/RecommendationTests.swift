import Foundation
import Testing
@testable import Domain

@Suite("Recommendations")
struct RecommendationTests {
    private let calendar = Fixture.calendar()

    /// Builds completed tasks on each of the given days.
    private func history(_ title: String, days: [EpochDay], priority: Priority = .medium, estimate: Int? = nil) -> [WorkTask] {
        days.map { day in
            var task = Fixture.task(title, priority: priority, status: .completed, day: day, estimate: estimate)
            task.completedAt = calendar.date(day: day, minutesFromMidnight: 10 * 60)
            return task
        }
    }

    @Test("Work recorded every weekday for three weeks is recommended as a weekday rule")
    func weekdayPattern() {
        let now = Fixture.date("2026-03-20 08:00", calendar: calendar) // Friday
        let today = calendar.epochDay(for: now)
        let weekdays = stride(from: -20, through: -1, by: 1)
            .map { today.adding(days: $0) }
            .filter { !calendar.isWeekend(day: $0) }

        let engine = RecommendationEngine(settings: .default, calendar: calendar)
        let results = engine.recommendations(
            history: history("Database health check", days: weekdays, estimate: 15),
            existingTemplates: [],
            decisions: [:],
            now: now
        )
        let recommendation = results.first
        #expect(recommendation != nil)
        #expect(recommendation?.rule == .weekdays)
        #expect((recommendation?.confidence ?? 0) > 0.9)
        #expect(recommendation?.suggestedEstimateMinutes == 15)
        #expect(recommendation?.representativeTitle == "Database health check")
        #expect(recommendation?.occurrenceCount == weekdays.count)
    }

    @Test("Work recorded on one weekday each week is recommended as a weekly rule")
    func weeklyPattern() {
        let now = Fixture.date("2026-03-20 08:00", calendar: calendar)
        let today = calendar.epochDay(for: now)
        let mondays = (1...4).map { today.adding(days: -($0 * 7) - 4) }

        let engine = RecommendationEngine(settings: .default, calendar: calendar)
        let results = engine.recommendations(
            history: history("Weekly backup verification", days: mondays),
            existingTemplates: [],
            decisions: [:],
            now: now
        )
        let recommendation = results.first
        #expect(recommendation != nil)
        if case let .weekly(interval, days) = recommendation?.rule {
            #expect(interval == 1)
            #expect(days == [.monday])
        } else {
            Issue.record("Expected a weekly rule, got \(String(describing: recommendation?.rule))")
        }
    }

    @Test("Occasional work does not produce a recommendation")
    func noFalsePositives() {
        let now = Fixture.date("2026-03-20 08:00", calendar: calendar)
        let today = calendar.epochDay(for: now)
        let engine = RecommendationEngine(settings: .default, calendar: calendar)

        // Twice is below the evidence threshold.
        let sparse = engine.recommendations(
            history: history("Rare chore", days: [today.adding(days: -20), today.adding(days: -3)]),
            existingTemplates: [],
            decisions: [:],
            now: now
        )
        #expect(sparse.isEmpty)

        // Three scattered days with no shape should not look like a pattern.
        let scattered = engine.recommendations(
            history: history("Random work", days: [
                today.adding(days: -31), today.adding(days: -17), today.adding(days: -2),
            ]),
            existingTemplates: [],
            decisions: [:],
            now: now
        )
        #expect(scattered.isEmpty)
    }

    @Test("Dismissed suggestions and existing templates are never suggested again")
    func respectsUserDecisions() {
        let now = Fixture.date("2026-03-20 08:00", calendar: calendar)
        let today = calendar.epochDay(for: now)
        let days = stride(from: -14, through: -1, by: 1).map { today.adding(days: $0) }
        let records = history("Morning log review", days: days)
        let engine = RecommendationEngine(settings: .default, calendar: calendar)
        let signature = TitleSignature.make(from: "Morning log review")

        #expect(!engine.recommendations(history: records, existingTemplates: [], decisions: [:], now: now).isEmpty)

        let dismissed = engine.recommendations(
            history: records,
            existingTemplates: [],
            decisions: [signature: .dismissed],
            now: now
        )
        #expect(dismissed.isEmpty)

        let alreadyRecurring = engine.recommendations(
            history: records,
            existingTemplates: [RecurrenceTemplate(title: "Morning log review", rule: .daily(interval: 1))],
            decisions: [:],
            now: now
        )
        #expect(alreadyRecurring.isEmpty)
    }

    @Test("Titles that differ only by date or case collapse to one pattern")
    func signatureNormalisation() {
        #expect(TitleSignature.make(from: "Database Health Check (2026-03-02)")
            == TitleSignature.make(from: "database health check"))
        #expect(TitleSignature.make(from: "Daily standup") == TitleSignature.make(from: "Standup"))
        #expect(TitleSignature.make(from: "Deploy API") != TitleSignature.make(from: "Deploy worker"))
    }
}

import Foundation
import Domain

/// What the user's own records say: patterns, how full days are, and the week
/// behind and ahead.
public struct InsightService: Sendable {
    let tasks: any TaskRepository
    let sessions: any WorkSessionRepository
    let plans: any DailyPlanRepository
    let categories: any CategoryRepository
    let analytics: AnalyticsService
    let planning: PlanningService
    let timeSource: any TimeSource
    let settings: any SettingsProviding

    public func insights(range: ClosedRange<Int>) async throws -> WorkInsights {
        let calendar = timeSource.calendar
        let analyzer = ProductivityAnalyzer(calendar: calendar, settings: settings.current)
        let relevant = try await tasks.tasks(matching: TaskQuery()).filter { range.contains(analyzer.reportingDay(for: $0).value) }
        let start = calendar.date(from: EpochDay(range.lowerBound))
        let end = calendar.date(from: EpochDay(range.upperBound).adding(days: 1))
        // Clipped to the range, so a session over midnight counts only its part.
        let inRange = try await sessions.sessions(in: start...end).map { session in
            var clipped = session
            clipped.startedAt = max(session.startedAt, start)
            if let sessionEnd = session.endedAt { clipped.endedAt = min(sessionEnd, end) }
            return clipped
        }
        // Estimates are compared with all the time a task took, not only here.
        let all = try await sessions.sessions(taskIDs: relevant.map(\.id))
        let byID = Dictionary(try await categories.all(includeArchived: true).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var insights = WorkInsights.build(tasks: relevant, sessions: all, categories: byID, now: timeSource.now, calendar: calendar)
        insights.minutesByHour = WorkInsights.build(
            tasks: [], sessions: inRange, categories: [:], now: timeSource.now, calendar: calendar
        ).minutesByHour
        return insights
    }

    /// How full each day is, against that day's own hours.
    public func loads(for agendas: [DayAgenda]) async throws -> [EpochDay: DayLoad] {
        guard let first = agendas.map(\.day).min(), let last = agendas.map(\.day).max() else { return [:] }
        let current = settings.current
        let byDay = Dictionary(try await plans.plans(in: first.value...last.value).map { ($0.day, $0) }, uniquingKeysWith: { first, _ in first })
        return Dictionary(uniqueKeysWithValues: agendas.map { agenda in
            let plan = byDay[agenda.day]
            return (agenda.day, DayLoad(
                agenda: agenda,
                hours: plan?.workingHours(settings: current) ?? WorkingHours(settings: current),
                // Hours chosen for a day off make it a working day.
                isWorkingDay: current.isWorkingDay(agenda.day, calendar: timeSource.calendar) || plan?.isConfirmed == true,
                defaultEstimate: current.defaultEstimateMinutes
            ))
        })
    }

    /// The last finished week and the one to plan: from Friday on that is this
    /// week and the next, before that last week and this one.
    public func weeklyReview() async throws -> WeeklyReview {
        let calendar = timeSource.calendar
        let today = timeSource.today
        let thisWeek = analytics.weekRange(containing: today).lowerBound
        let weekday = calendar.component(.weekday, from: calendar.date(from: today))
        let isEndOfWeek = weekday == 6 || today.value - thisWeek >= 5
        let next = EpochDay(isEndOfWeek ? thisWeek + 7 : thisWeek)
        let last = next.adding(days: -7)
        let range = last.value...last.adding(days: 6).value

        let completed = try await tasks.tasks(matching: TaskQuery(statuses: [.completed])).filter {
            $0.completedAt.map { range.contains(calendar.epochDay(for: $0).value) } ?? false
        }
        let open = try await tasks.tasks(matching: .open())
        return WeeklyReview(
            lastWeek: last...last.adding(days: 6),
            nextWeek: next...next.adding(days: 6),
            statistics: try await analytics.statistics(range: range),
            completedPoints: completed.reduce(0) { $0 + ($1.points ?? 0) },
            pointsPerDay: try await planning.velocity(for: today).pointsPerDay,
            oftenDelayed: open.filter { $0.carriedOverCount >= 2 }
                .sorted { ($0.carriedOverCount, $1.title) > ($1.carriedOverCount, $0.title) },
            leftovers: open.filter { $0.plannedDay.map { $0 < max(next, today) } ?? false }
                .sorted { ($0.plannedDay?.value ?? 0, $0.planOrder) < ($1.plannedDay?.value ?? 0, $1.planOrder) },
            insights: try await insights(range: range)
        )
    }
}

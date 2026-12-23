import Foundation
import os
import XLSXKit
import Domain

/// Gathers the records a report covers and writes the Excel workbook.
public struct ExportService: Sendable {
    private let logger = Logger(subsystem: "com.kynora.app", category: "export")
    private let tasks: any TaskRepository
    private let sessions: any WorkSessionRepository
    private let events: any TaskEventRepository
    private let notes: any NoteRepository
    private let plans: any DailyPlanRepository
    private let categories: any CategoryRepository
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding
    private let captures: @Sendable (ClosedRange<Int>) async throws -> [ReportCapture]

    public init(
        tasks: any TaskRepository,
        sessions: any WorkSessionRepository,
        events: any TaskEventRepository,
        notes: any NoteRepository,
        plans: any DailyPlanRepository,
        categories: any CategoryRepository,
        timeSource: any TimeSource,
        settings: any SettingsProviding,
        captures: @escaping @Sendable (ClosedRange<Int>) async throws -> [ReportCapture] = { _ in [] }
    ) {
        self.tasks = tasks
        self.sessions = sessions
        self.events = events
        self.notes = notes
        self.plans = plans
        self.categories = categories
        self.timeSource = timeSource
        self.settings = settings
        self.captures = captures
    }

    /// Collects everything a report needs in one pass.
    public func reportData(for range: ReportRange) async throws -> ReportData {
        let calendar = timeSource.calendar
        let allTasks = try await tasks.tasks(matching: TaskQuery(sort: .createdAt, ascending: true))
        let analyzer = ProductivityAnalyzer(calendar: calendar, settings: settings.current)

        let reportingDays = allTasks.map { analyzer.reportingDay(for: $0).value }
        let earliest = EpochDay(reportingDays.min() ?? timeSource.today.value)
        let latest = EpochDay(reportingDays.max() ?? timeSource.today.value)
        let resolved = range.resolve(calendar: calendar, earliest: earliest, latest: latest)

        // A task belongs to the report if its reporting day falls in range, or
        // if any of its planned span overlaps it — so a long-running task is
        // not missing from the Gantt just because it completed later.
        let relevant = allTasks.filter { task in
            if resolved.contains(analyzer.reportingDay(for: task).value) { return true }
            if let day = task.plannedDay, resolved.contains(day.value) { return true }
            if let dueAt = task.dueAt, resolved.contains(calendar.epochDay(for: dueAt).value) { return true }
            return false
        }

        let start = calendar.date(from: EpochDay(resolved.lowerBound))
        let end = calendar.date(from: EpochDay(resolved.upperBound).adding(days: 1))

        let sessionsByTask = Dictionary(
            grouping: try await sessions.sessions(taskIDs: relevant.map(\.id)),
            by: \.taskID
        )

        let allCategories = try await categories.all(includeArchived: true)
        let dayPlans = try await plans.plans(in: resolved)

        return ReportData(
            range: resolved,
            rangeTitle: range.title,
            generatedAt: timeSource.now,
            calendar: calendar,
            settings: settings.current,
            tasks: relevant,
            sessionsByTask: sessionsByTask,
            events: try await events.events(in: start...end),
            notes: try await notes.notes(in: resolved),
            categories: Dictionary(uniqueKeysWithValues: allCategories.map { ($0.id, $0) }),
            plans: Dictionary(uniqueKeysWithValues: dayPlans.map { ($0.day, $0) }),
            statistics: analyzer.statistics(
                range: resolved,
                tasks: relevant,
                sessions: sessionsByTask.values.flatMap { $0 },
                categories: allCategories,
                now: timeSource.now
            ),
            captures: try await captures(resolved)
        )
    }

    public func workbook(
        for range: ReportRange,
        scale: ReportWorkbookBuilder.TimelineScale? = nil
    ) async throws -> Workbook {
        ReportWorkbookBuilder(data: try await reportData(for: range), scale: scale).build()
    }

    @discardableResult
    public func export(
        range: ReportRange,
        to url: URL,
        scale: ReportWorkbookBuilder.TimelineScale? = nil
    ) async throws -> URL {
        let workbook = try await workbook(for: range, scale: scale)
        do {
            try workbook.write(to: url, modified: timeSource.now)
        } catch {
            throw DomainError.persistence("Could not write the workbook: \(error.localizedDescription)")
        }
        logger.info("Exported \(range.title, privacy: .public) to \(url.lastPathComponent, privacy: .public)")
        return url
    }

    /// Suggested file name, e.g. `Kynora-Weekly-2026-12-17.xlsx`. The stamp
    /// is always Gregorian ASCII digits, whatever the user's locale.
    public func suggestedFileName(for range: ReportRange) -> String {
        let stamp = timeSource.now.formatted(ReportFormatting(for: timeSource.calendar).isoDay)
        let label = switch range {
        case .day: "Daily"
        case .week: "Weekly"
        case .month: "Monthly"
        case .custom: "Range"
        case .all: "History"
        }
        return "Kynora-\(label)-\(stamp).xlsx"
    }
}

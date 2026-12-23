import Foundation
import XLSXKit
import Domain

/// Turns a `ReportData` snapshot into a four-sheet Excel workbook.
///
/// Pure and deterministic — the same data always produces the same bytes,
/// which is what lets the export be covered by tests. Dates are rendered
/// through `ReportFormatting` (fixed `en_US_POSIX` locale), so the user's
/// language and region never leak into the file.
public struct ReportWorkbookBuilder: Sendable {
    /// How wide one Gantt column is in time.
    public enum TimelineScale: Sendable {
        case daily
        case weekly

        /// Long ranges collapse to weeks so the chart stays readable (and the
        /// sheet stays inside Excel's column limit).
        static func automatic(for range: ClosedRange<Int>) -> TimelineScale {
            range.count > 70 ? .weekly : .daily
        }
    }

    private let data: ReportData
    private let scale: TimelineScale
    private let formatting: ReportFormatting

    public init(data: ReportData, scale: TimelineScale? = nil) {
        self.data = data
        self.scale = scale ?? TimelineScale.automatic(for: data.range)
        self.formatting = ReportFormatting(for: data.calendar)
    }

    public func build() -> Workbook {
        Workbook(
            sheets: [taskSummarySheet(), workLogSheet(), productivitySheet(), ganttSheet()]
                + (data.captures.isEmpty ? [] : [screenshotSheet()]),
            title: "\(data.rangeTitle) — Kynora",
            creator: "Kynora",
            calendar: data.calendar
        )
    }

    // MARK: - Screenshots (only when there are any)

    private func screenshotSheet() -> Worksheet {
        var sheet = Worksheet(name: "Screenshots")
        sheet.showGridlines = false
        appendTitle(to: &sheet, title: "Screenshots", columns: 4)
        sheet.append(["Time", "Task", "Image", "Remark"].map { .text($0, style: ReportStyles.header) })
        for capture in data.captures {
            if let jpeg = capture.jpeg {
                sheet.images.append(SheetImage(row: sheet.rows.count, column: 2, jpeg: jpeg, width: capture.width / 2, height: capture.height / 2))
                sheet.rowHeights[sheet.rows.count] = Double(capture.height / 2) * 0.75 + 6
            }
            sheet.append([
                .date(capture.takenAt, style: ReportStyles.dateTime), .text(capture.taskTitle, style: ReportStyles.cellWrapped),
                .blank(style: ReportStyles.cell), .text(capture.state, style: ReportStyles.cellWrapped),
            ])
        }
        sheet.columnWidths = [
            ColumnWidth(firstColumn: 0, lastColumn: 0, width: 18), ColumnWidth(firstColumn: 1, lastColumn: 1, width: 40),
            ColumnWidth(firstColumn: 2, lastColumn: 2, width: 36), ColumnWidth(firstColumn: 3, lastColumn: 3, width: 32),
        ]
        return sheet
    }

    // MARK: - Sheet 1: Task Summary

    private func taskSummarySheet() -> Worksheet {
        var sheet = Worksheet(name: "Task Summary")
        sheet.showGridlines = false

        let headers = [
            "Task ID", "Task Name", "Category", "Priority", "Status",
            "Planned Start", "Planned End", "Actual Start", "Actual End",
            "Estimated (min)", "Actual (min)", "Completion %", "Notes",
        ]
        appendTitle(to: &sheet, title: "Task Summary", columns: headers.count)
        let headerRow = sheet.rows.count
        sheet.append(headers.map { .text($0, style: ReportStyles.header) })

        let ordered = data.tasks.sorted { lhs, rhs in
            let lhsDay = lhs.plannedDay?.value ?? Int.max
            let rhsDay = rhs.plannedDay?.value ?? Int.max
            if lhsDay != rhsDay { return lhsDay < rhsDay }
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.createdAt < rhs.createdAt
        }

        for task in ordered {
            let sessions = (data.sessionsByTask[task.id] ?? []).sorted { $0.startedAt < $1.startedAt }
            let actualStart = sessions.first?.startedAt
            let actualEnd = sessions.compactMap(\.endedAt).max()

            sheet.append([
                .text(String(task.id.rawValue.prefix(8)), style: ReportStyles.cell),
                .text(task.title, style: ReportStyles.cellWrapped),
                .text(data.categoryName(for: task), style: ReportStyles.cell),
                .text(task.priority.title, style: priorityCellStyle(task.priority)),
                .text(statusLabel(for: task), style: ReportStyles.cellCentered),
                dateCell(plannedStart(of: task)),
                dateCell(plannedEnd(of: task)),
                dateCell(actualStart),
                dateCell(actualEnd),
                numberCell(task.estimatedMinutes),
                numberCell(data.actualMinutes(for: task)),
                .number(completionPercent(of: task), style: ReportStyles.percent),
                .text(notesSummary(for: task), style: ReportStyles.cellWrapped),
            ])
        }

        sheet.columnWidths = [
            ColumnWidth(firstColumn: 0, lastColumn: 0, width: 10),
            ColumnWidth(firstColumn: 1, lastColumn: 1, width: 42),
            ColumnWidth(firstColumn: 2, lastColumn: 2, width: 16),
            ColumnWidth(firstColumn: 3, lastColumn: 4, width: 12),
            ColumnWidth(firstColumn: 5, lastColumn: 8, width: 17),
            ColumnWidth(firstColumn: 9, lastColumn: 11, width: 13),
            ColumnWidth(firstColumn: 12, lastColumn: 12, width: 48),
        ]
        sheet.freezeAt = (row: headerRow + 1, column: 2)

        let lastRow = max(headerRow + 1, sheet.rows.count - 1)
        sheet.autoFilter = CellRange(firstRow: headerRow, firstColumn: 0, lastRow: lastRow, lastColumn: headers.count - 1)
        sheet.conditionalFormats = [
            ConditionalFormat(
                range: CellRange(firstRow: headerRow + 1, firstColumn: 11, lastRow: lastRow, lastColumn: 11),
                rule: .dataBar(colorARGB: "FF63C384")
            ),
            ConditionalFormat(
                range: CellRange(firstRow: headerRow + 1, firstColumn: 4, lastRow: lastRow, lastColumn: 4),
                rule: .cellEquals("Completed", DifferentialStyle(fillARGB: "FFD7F3DE", fontColorARGB: "FF136B2F"))
            ),
            ConditionalFormat(
                range: CellRange(firstRow: headerRow + 1, firstColumn: 4, lastRow: lastRow, lastColumn: 4),
                rule: .cellEquals("Overdue", DifferentialStyle(fillARGB: "FFFFD7D5", fontColorARGB: "FF9C0006", bold: true))
            ),
            ConditionalFormat(
                range: CellRange(firstRow: headerRow + 1, firstColumn: 4, lastRow: lastRow, lastColumn: 4),
                rule: .cellEquals("Delayed", DifferentialStyle(fillARGB: "FFFFEBCC", fontColorARGB: "FF9C5700"))
            ),
        ]
        return sheet
    }

    // MARK: - Sheet 2: Daily Work Log

    private func workLogSheet() -> Worksheet {
        var sheet = Worksheet(name: "Daily Work Log")
        sheet.showGridlines = false

        let headers = ["Date", "Time", "Task", "Category", "Activity", "Detail", "Duration (min)"]
        appendTitle(to: &sheet, title: "Daily Work Log", columns: headers.count)
        let headerRow = sheet.rows.count
        sheet.append(headers.map { .text($0, style: ReportStyles.header) })

        struct Entry {
            let at: Date
            let task: WorkTask?
            let activity: String
            let detail: String
            let minutes: Int?
        }

        let tasksByID = Dictionary(uniqueKeysWithValues: data.tasks.map { ($0.id, $0) })
        var entries: [Entry] = []

        for (taskID, sessions) in data.sessionsByTask {
            for session in sessions {
                let minutes = session.seconds(now: data.generatedAt) / 60
                entries.append(
                    Entry(
                        at: session.startedAt,
                        task: tasksByID[taskID],
                        activity: session.isRunning ? "Working (running)" : "Worked",
                        detail: session.note ?? "",
                        minutes: minutes
                    )
                )
            }
        }

        for event in data.events {
            entries.append(
                Entry(
                    at: event.at,
                    task: tasksByID[event.taskID],
                    activity: activityLabel(for: event),
                    detail: event.detail ?? "",
                    minutes: nil
                )
            )
        }

        for note in data.notes where note.taskID == nil {
            entries.append(
                Entry(at: note.createdAt, task: nil, activity: note.kind.title, detail: note.body, minutes: nil)
            )
        }

        var lastDay: EpochDay?
        for entry in entries.sorted(by: { $0.at < $1.at }) {
            let day = data.calendar.epochDay(for: entry.at)
            let banded = lastDay != nil && day.value % 2 == 0
            let base = banded
                ? ReportStyles.cell.with { $0.fillARGB = ReportStyles.bandFill }
                : ReportStyles.cell
            lastDay = day

            sheet.append([
                Cell(.date(entry.at), style: base.with { $0.numberFormat = "yyyy-mm-dd"; $0.horizontal = .center }),
                Cell(.date(entry.at), style: base.with { $0.numberFormat = "hh:mm"; $0.horizontal = .center }),
                .text(entry.task?.title ?? "—", style: base.with { $0.wrapText = true }),
                .text(entry.task.map(data.categoryName) ?? "", style: base),
                .text(entry.activity, style: base),
                .text(entry.detail, style: base.with { $0.wrapText = true }),
                entry.minutes.map { Cell(.integer($0), style: base.with { $0.numberFormat = "0"; $0.horizontal = .right }) }
                    ?? Cell(.empty, style: base),
            ])
        }

        if entries.isEmpty {
            sheet.append([.text("No activity recorded in this period.", style: ReportStyles.cell)])
        }

        sheet.columnWidths = [
            ColumnWidth(firstColumn: 0, lastColumn: 1, width: 12),
            ColumnWidth(firstColumn: 2, lastColumn: 2, width: 40),
            ColumnWidth(firstColumn: 3, lastColumn: 3, width: 16),
            ColumnWidth(firstColumn: 4, lastColumn: 4, width: 20),
            ColumnWidth(firstColumn: 5, lastColumn: 5, width: 52),
            ColumnWidth(firstColumn: 6, lastColumn: 6, width: 14),
        ]
        sheet.freezeAt = (row: headerRow + 1, column: 0)
        return sheet
    }

    // MARK: - Sheet 3: Productivity Report

    private func productivitySheet() -> Worksheet {
        var sheet = Worksheet(name: "Productivity Report")
        sheet.showGridlines = false
        appendTitle(to: &sheet, title: "Productivity Report", columns: 6)

        let statistics = data.statistics
        let estimated = statistics.estimatedMinutes
        let actual = statistics.actualMinutes

        sheet.appendBlankRow()
        sheet.append([.text("Overview", style: ReportStyles.sectionTitle)])
        let metrics: [(String, Cell)] = [
            ("Total tasks", .number(statistics.totalTasks, style: ReportStyles.number)),
            ("Completed", .number(statistics.completedTasks, style: ReportStyles.number)),
            ("Still open", .number(statistics.openTasks, style: ReportStyles.number)),
            ("Overdue", .number(statistics.overdueTasks, style: ReportStyles.number)),
            ("Cancelled", .number(statistics.cancelledTasks, style: ReportStyles.number)),
            ("Completion rate", .number(round(statistics.completionRate * 100), style: ReportStyles.percent)),
            ("Estimated time (min)", .number(estimated, style: ReportStyles.number)),
            ("Actual time (min)", .number(actual, style: ReportStyles.number)),
            (
                "Estimate accuracy",
                estimated > 0
                    ? Cell(.number(round(Double(actual) / Double(estimated) * 100)), style: ReportStyles.percent)
                    : Cell(.text("—"), style: ReportStyles.cellCentered)
            ),
            ("Average completed per day", .number(round(statistics.averageDailyCompleted * 10) / 10, style: ReportStyles.decimal)),
        ]
        for metric in metrics {
            sheet.append([.text(metric.0, style: ReportStyles.metricLabel), metric.1])
        }

        sheet.appendBlankRow()
        sheet.append([.text("By day", style: ReportStyles.sectionTitle)])
        sheet.append(
            ["Date", "Planned", "Completed", "Open", "Overdue", "Estimated (min)", "Actual (min)", "Completion %"]
                .map { .text($0, style: ReportStyles.header) }
        )
        let byDayFirstRow = sheet.rows.count
        for day in statistics.days {
            sheet.append([
                Cell(.date(data.calendar.date(from: day.day)), style: ReportStyles.date),
                .number(day.plannedCount, style: ReportStyles.number),
                .number(day.completedCount, style: ReportStyles.number),
                .number(day.openCount, style: ReportStyles.number),
                .number(day.overdueCount, style: ReportStyles.number),
                .number(day.estimatedMinutes, style: ReportStyles.number),
                .number(day.actualMinutes, style: ReportStyles.number),
                .number(round(day.completionRate * 100), style: ReportStyles.percent),
            ])
        }
        let byDayLastRow = max(byDayFirstRow, sheet.rows.count - 1)

        sheet.appendBlankRow()
        sheet.append([.text("By category", style: ReportStyles.sectionTitle)])
        sheet.append(["Category", "Tasks", "Actual (min)", "Share of time"].map { .text($0, style: ReportStyles.header) })
        let categoryTotal = max(1, statistics.byCategory.reduce(0) { $0 + $1.minutes })
        for slice in statistics.byCategory {
            sheet.append([
                .text(slice.label, style: ReportStyles.cell),
                .number(slice.count, style: ReportStyles.number),
                .number(slice.minutes, style: ReportStyles.number),
                .number(round(Double(slice.minutes) / Double(categoryTotal) * 100), style: ReportStyles.percent),
            ])
        }

        sheet.appendBlankRow()
        sheet.append([.text("By priority", style: ReportStyles.sectionTitle)])
        sheet.append(["Priority", "Tasks", "Actual (min)", "Share of tasks"].map { .text($0, style: ReportStyles.header) })
        let priorityTotal = max(1, statistics.byPriority.reduce(0) { $0 + $1.count })
        for slice in statistics.byPriority {
            sheet.append([
                .text(slice.label, style: ReportStyles.cell),
                .number(slice.count, style: ReportStyles.number),
                .number(slice.minutes, style: ReportStyles.number),
                .number(round(Double(slice.count) / Double(priorityTotal) * 100), style: ReportStyles.percent),
            ])
        }

        sheet.columnWidths = [
            ColumnWidth(firstColumn: 0, lastColumn: 0, width: 26),
            ColumnWidth(firstColumn: 1, lastColumn: 7, width: 15),
        ]
        sheet.conditionalFormats = [
            ConditionalFormat(
                range: CellRange(firstRow: byDayFirstRow, firstColumn: 7, lastRow: byDayLastRow, lastColumn: 7),
                rule: .dataBar(colorARGB: "FF63C384")
            ),
        ]
        return sheet
    }

    // MARK: - Sheet 4: Gantt Chart

    private func ganttSheet() -> Worksheet {
        var sheet = Worksheet(name: "Gantt Chart")
        sheet.showGridlines = false

        let columns = timelineColumns()
        let labelColumns = 4 // Task · Category · Priority · Status
        let totalColumns = labelColumns + columns.count

        appendTitle(to: &sheet, title: "Gantt Chart", columns: totalColumns)
        sheet.append([
            .text(
                scale == .daily ? "One column per day · planned bar above, actual work below"
                                : "One column per week · planned bar above, actual work below",
                style: ReportStyles.subtitle
            ),
        ])
        sheet.appendBlankRow()

        // Period band (month, or month+week number on the weekly scale).
        var periodRow: [Cell] = (0..<labelColumns).map { _ in Cell(.empty, style: ReportStyles.cell) }
        var merges: [CellRange] = []
        let periodRowIndex = sheet.rows.count
        var runStart = 0
        for (index, column) in columns.enumerated() {
            let isLast = index == columns.count - 1
            let changesNext = isLast || columns[index + 1].periodLabel != column.periodLabel
            periodRow.append(
                .text(
                    index == runStart ? column.periodLabel : "",
                    style: ReportStyles.header.with { $0.horizontal = .left }
                )
            )
            if changesNext {
                if index > runStart {
                    merges.append(
                        CellRange(
                            firstRow: periodRowIndex,
                            firstColumn: labelColumns + runStart,
                            lastRow: periodRowIndex,
                            lastColumn: labelColumns + index
                        )
                    )
                }
                runStart = index + 1
            }
        }
        sheet.append(periodRow)

        // Column header: day number (or week start) plus weekday initial.
        var headerCells: [Cell] = [
            .text("Task", style: ReportStyles.header),
            .text("Category", style: ReportStyles.header),
            .text("Priority", style: ReportStyles.header),
            .text("Status", style: ReportStyles.header),
        ]
        headerCells.append(
            contentsOf: columns.map { column in
                Cell(
                    .text(column.shortLabel),
                    style: ReportStyles.header.with {
                        $0.fontSize = 9
                        $0.horizontal = .center
                        $0.fillARGB = column.isWeekend ? "FF3A5A85" : ReportStyles.headerFill
                    }
                )
            }
        )
        let headerRowIndex = sheet.rows.count
        sheet.append(headerCells)

        let today = data.calendar.epochDay(for: data.generatedAt)
        let ordered = data.tasks
            .filter { data.plannedSpan(for: $0) != nil || !data.workedDays(for: $0).isEmpty }
            .sorted { lhs, rhs in
                let lhsStart = data.plannedSpan(for: lhs)?.lowerBound ?? Int.max
                let rhsStart = data.plannedSpan(for: rhs)?.lowerBound ?? Int.max
                if lhsStart != rhsStart { return lhsStart < rhsStart }
                return lhs.priority > rhs.priority
            }

        for task in ordered {
            let span = data.plannedSpan(for: task)
            let worked = data.workedDays(for: task)
            let isDelayed = task.isOverdue(at: data.generatedAt, calendar: data.calendar)
                || (task.status.isOpen && (task.plannedDay.map { $0 < today } ?? false))
            let plannedFill = task.status == .completed
                ? ReportStyles.completedFill
                : (isDelayed ? ReportStyles.delayedFill : ReportStyles.priorityFill(task.priority))

            let firstRow = sheet.rows.count
            var plannedRow: [Cell] = [
                .text(task.title, style: ReportStyles.cellWrapped),
                .text(data.categoryName(for: task), style: ReportStyles.cell),
                .text(task.priority.title, style: priorityCellStyle(task.priority)),
                .text(statusLabel(for: task), style: ReportStyles.cellCentered),
            ]
            var actualRow: [Cell] = [
                .text("", style: ReportStyles.cell),
                .text("", style: ReportStyles.cell),
                .text("", style: ReportStyles.cell),
                .text("actual", style: ReportStyles.cellCentered.with { $0.fontSize = 9; $0.fontColorARGB = ReportStyles.muted }),
            ]

            for column in columns {
                let background = ReportStyles.ganttBackground(
                    isWeekend: column.isWeekend,
                    isToday: column.contains(today)
                )
                let isPlanned = span.map { column.intersects($0) } ?? false
                plannedRow.append(isPlanned ? Cell(.empty, style: ReportStyles.bar(plannedFill)) : Cell(.empty, style: background))

                let didWork = worked.contains { column.contains($0) }
                actualRow.append(didWork ? Cell(.empty, style: ReportStyles.bar(ReportStyles.actualFill)) : Cell(.empty, style: background))
            }

            sheet.append(plannedRow)
            sheet.append(actualRow)
            merges.append(CellRange(firstRow: firstRow, firstColumn: 0, lastRow: firstRow + 1, lastColumn: 0))
            merges.append(CellRange(firstRow: firstRow, firstColumn: 1, lastRow: firstRow + 1, lastColumn: 1))
            merges.append(CellRange(firstRow: firstRow, firstColumn: 2, lastRow: firstRow + 1, lastColumn: 2))
        }

        if ordered.isEmpty {
            sheet.append([.text("No scheduled work in this period.", style: ReportStyles.cell)])
        }

        // Legend.
        sheet.appendBlankRow()
        sheet.append([.text("Legend", style: ReportStyles.sectionTitle)])
        let legend: [(String, String)] = [
            ("Critical", ReportStyles.priorityFill(.critical)),
            ("High", ReportStyles.priorityFill(.high)),
            ("Medium", ReportStyles.priorityFill(.medium)),
            ("Low", ReportStyles.priorityFill(.low)),
            ("Completed", ReportStyles.completedFill),
            ("Delayed / overdue", ReportStyles.delayedFill),
            ("Actual work", ReportStyles.actualFill),
            ("Weekend", ReportStyles.weekendFill),
            ("Today", ReportStyles.todayFill),
        ]
        for entry in legend {
            sheet.append([
                .text(entry.0, style: ReportStyles.cell),
                Cell(.empty, style: ReportStyles.legendSwatch(entry.1)),
            ])
        }

        sheet.merges = merges
        sheet.columnWidths = [
            ColumnWidth(firstColumn: 0, lastColumn: 0, width: 38),
            ColumnWidth(firstColumn: 1, lastColumn: 1, width: 16),
            ColumnWidth(firstColumn: 2, lastColumn: 3, width: 11),
            ColumnWidth(firstColumn: labelColumns, lastColumn: totalColumns - 1, width: scale == .daily ? 3.2 : 5.5),
        ]
        sheet.freezeAt = (row: headerRowIndex + 1, column: labelColumns)
        return sheet
    }

    // MARK: - Timeline

    private struct TimelineColumn {
        let range: ClosedRange<Int>
        let shortLabel: String
        let periodLabel: String
        let isWeekend: Bool

        func contains(_ day: EpochDay) -> Bool { range.contains(day.value) }
        func intersects(_ other: ClosedRange<Int>) -> Bool {
            range.lowerBound <= other.upperBound && other.lowerBound <= range.upperBound
        }
    }

    private func timelineColumns() -> [TimelineColumn] {
        let calendar = data.calendar
        let monthYear = formatting.monthYear

        switch scale {
        case .daily:
            return data.range.map { value in
                let day = EpochDay(value)
                let date = calendar.date(from: day)
                let weekday = calendar.component(.weekday, from: date)
                let initial = Weekday(rawValue: weekday)?.shortName.prefix(1) ?? "?"
                return TimelineColumn(
                    range: value...value,
                    shortLabel: "\(calendar.component(.day, from: date))\n\(initial)",
                    periodLabel: date.formatted(monthYear),
                    isWeekend: calendar.isDateInWeekend(date)
                )
            }
        case .weekly:
            var columns: [TimelineColumn] = []
            var cursor = data.range.lowerBound
            while cursor <= data.range.upperBound {
                let date = calendar.date(from: EpochDay(cursor))
                let interval = calendar.dateInterval(of: .weekOfYear, for: date)
                let start = interval.map { calendar.epochDay(for: $0.start).value } ?? cursor
                let end = min(start + 6, data.range.upperBound)
                let weekNumber = calendar.component(.weekOfYear, from: date)
                columns.append(
                    TimelineColumn(
                        range: max(start, data.range.lowerBound)...end,
                        shortLabel: "W\(weekNumber)",
                        periodLabel: date.formatted(monthYear),
                        isWeekend: false
                    )
                )
                cursor = end + 1
            }
            return columns
        }
    }

    // MARK: - Shared helpers

    private func appendTitle(to sheet: inout Worksheet, title: String, columns: Int) {
        let style = formatting.dayMonthYear
        let first = data.calendar.date(from: EpochDay(data.range.lowerBound))
        let last = data.calendar.date(from: EpochDay(data.range.upperBound))

        sheet.append([.text("\(title) — \(data.rangeTitle)", style: ReportStyles.title)])
        sheet.append([
            .text(
                "\(first.formatted(style)) to \(last.formatted(style))"
                    + " · generated \(data.generatedAt.formatted(style))"
                    + " · \(data.tasks.count) task(s)",
                style: ReportStyles.subtitle
            ),
        ])
        sheet.appendBlankRow()
    }

    private func activityLabel(for event: TaskEvent) -> String {
        switch event.kind {
        case .created: "Created"
        case .statusChanged: event.toStatus.map { "Status → \($0.title)" } ?? "Status changed"
        case .rescheduled: "Rescheduled"
        case .carriedOver: "Carried over"
        case .sessionStarted: "Started"
        case .sessionStopped: "Stopped"
        case .progressNote: "Progress note"
        case .delayRecorded: "Delay reason"
        case .priorityChanged: "Priority changed"
        case .reminderFired: "Reminder"
        case .generatedFromTemplate: "Generated from recurring rule"
        case .movedToTrash: "Moved to Trash"
        case .restoredFromTrash: "Restored from Trash"
        }
    }

    private func statusLabel(for task: WorkTask) -> String {
        if task.isOverdue(at: data.generatedAt, calendar: data.calendar) { return "Overdue" }
        let today = data.calendar.epochDay(for: data.generatedAt)
        if task.status.isOpen, let planned = task.plannedDay, planned < today { return "Delayed" }
        return task.status.title
    }

    private func priorityCellStyle(_ priority: Priority) -> CellStyle {
        ReportStyles.cellCentered.with {
            $0.bold = priority >= .high
            $0.fontColorARGB = priority >= .high ? ReportStyles.priorityFill(priority) : ReportStyles.ink
        }
    }

    private func completionPercent(of task: WorkTask) -> Int {
        task.status == .completed ? 100 : task.completionPercent
    }

    private func plannedStart(of task: WorkTask) -> Date? {
        guard let day = task.plannedDay else { return nil }
        return data.calendar.date(day: day, minutesFromMidnight: task.scheduledStartMinutes ?? data.settings.workdayStartMinutes)
    }

    private func plannedEnd(of task: WorkTask) -> Date? {
        if let dueAt = task.dueAt { return dueAt }
        guard let start = plannedStart(of: task) else { return nil }
        let minutes = task.plannedMinutes(default: data.settings.defaultEstimateMinutes)
        return data.calendar.date(byAdding: .minute, value: minutes, to: start)
    }

    private func notesSummary(for task: WorkTask) -> String {
        var parts: [String] = []
        if let reason = task.delayReason, !reason.isEmpty { parts.append("Delay: \(reason)") }
        if task.carriedOverCount > 0 { parts.append("Carried over \(task.carriedOverCount)×") }
        if !task.details.isEmpty { parts.append(task.details) }
        let progress = data.notes
            .filter { $0.taskID == task.id }
            .sorted { $0.createdAt < $1.createdAt }
            .map(\.body)
        parts.append(contentsOf: progress)
        return parts.joined(separator: " · ")
    }

    private func dateCell(_ date: Date?) -> Cell {
        guard let date else { return Cell(.empty, style: ReportStyles.cell) }
        return Cell(.date(date), style: ReportStyles.dateTime)
    }

    private func numberCell(_ value: Int?) -> Cell {
        guard let value else { return Cell(.empty, style: ReportStyles.number) }
        return Cell(.integer(value), style: ReportStyles.number)
    }
}

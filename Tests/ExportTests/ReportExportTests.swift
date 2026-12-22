import Foundation
import Testing
@testable import Domain
@testable import Persistence
@testable import Services
@testable import XLSXKit

@Suite("Excel export")
struct ReportExportTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        calendar.firstWeekday = 2
        return calendar
    }()

    private static func date(_ string: String) -> Date {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = string.count > 10 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        return formatter.date(from: string)!
    }

    /// A week of realistic data: completed work, a delayed task, a running
    /// session, notes and a cancelled task.
    private func seededEnvironment() async throws -> (AppEnvironment, EpochDay) {
        let clock = FixedTimeSource(now: Self.date("2026-03-06 17:00"), calendar: Self.calendar)
        let environment = try await AppEnvironment.inMemory(timeSource: clock)
        let monday = Self.calendar.epochDay(for: Self.date("2026-03-02"))
        let categories = try await environment.stack.categories.all(includeArchived: false)
        let infrastructure = categories.first { $0.name == "Infrastructure" }!

        var tasks: [WorkTask] = []
        var sessions: [WorkSession] = []
        var events: [TaskEvent] = []
        var notes: [Note] = []

        for offset in 0..<4 {
            let day = monday.adding(days: offset)
            let start = Self.calendar.date(day: day, minutesFromMidnight: 9 * 60)
            var task = WorkTask(
                title: "Database health check",
                details: "Primary plus two replicas",
                categoryID: infrastructure.id,
                categoryNameSnapshot: infrastructure.name,
                priority: offset == 0 ? .critical : .medium,
                status: .completed,
                plannedDay: day,
                scheduledStartMinutes: 9 * 60,
                estimatedMinutes: 20,
                createdAt: start,
                updatedAt: start,
                completedAt: start.addingTimeInterval(1500)
            )
            task.completionPercent = 100
            tasks.append(task)
            sessions.append(WorkSession(taskID: task.id, startedAt: start, endedAt: start.addingTimeInterval(1500)))
            events.append(TaskEvent(taskID: task.id, kind: .created, at: start, toStatus: .planned))
            events.append(
                TaskEvent(taskID: task.id, kind: .statusChanged, at: start.addingTimeInterval(1500),
                          fromStatus: .inProgress, toStatus: .completed)
            )
            notes.append(Note(taskID: task.id, day: day, kind: .progress, body: "Replica lag normal", createdAt: start))
        }

        var delayed = WorkTask(
            title: "Upgrade staging cluster",
            categoryID: infrastructure.id,
            categoryNameSnapshot: infrastructure.name,
            priority: .high,
            status: .paused,
            plannedDay: monday.adding(days: 1),
            dueAt: Self.date("2026-03-04 17:00"),
            estimatedMinutes: 240,
            createdAt: Self.date("2026-03-03 09:00"),
            updatedAt: Self.date("2026-03-03 09:00")
        )
        delayed.completionPercent = 60
        delayed.carriedOverCount = 2
        delayed.delayReason = "Vendor ticket still open"
        tasks.append(delayed)
        sessions.append(
            WorkSession(
                taskID: delayed.id,
                startedAt: Self.date("2026-03-03 13:00"),
                endedAt: Self.date("2026-03-03 15:30"),
                note: "Blocked on vendor"
            )
        )

        let cancelled = WorkTask(
            title: "Evaluate alternative queue",
            priority: .low,
            status: .cancelled,
            plannedDay: monday.adding(days: 4),
            estimatedMinutes: 60,
            createdAt: Self.date("2026-03-06 09:00"),
            cancelledAt: Self.date("2026-03-06 10:00")
        )
        tasks.append(cancelled)
        notes.append(Note(day: monday.adding(days: 4), kind: .dailySummary, body: "Quiet day, mostly reviews",
                          createdAt: Self.date("2026-03-06 17:00")))

        try await environment.stack.writer.commit(
            tasks: tasks, events: events, sessions: sessions, notes: notes,
            plans: [DailyPlan(day: monday, capacityMinutes: 480, confirmedAt: Self.date("2026-03-02 09:00"))]
        )
        return (environment, monday)
    }

    func writeSample(to url: URL) async throws {
        let (environment, monday) = try await seededEnvironment()
        _ = try await environment.export.export(range: .week(containing: monday), to: url)
    }

    @Test("A weekly report has all four sheets with the specified columns")
    func sheetStructure() async throws {
        let (environment, monday) = try await seededEnvironment()
        let workbook = try await environment.export.workbook(for: .week(containing: monday))

        #expect(workbook.sheets.map(\.name) == [
            "Task Summary", "Daily Work Log", "Productivity Report", "Gantt Chart",
        ])

        let summary = workbook.sheets[0]
        let headerRow = try #require(summary.rows.first { row in
            row.contains { if case .text("Task ID") = $0.value { true } else { false } }
        })
        let headers = headerRow.compactMap { cell -> String? in
            if case let .text(value) = cell.value { return value } else { return nil }
        }
        #expect(headers == [
            "Task ID", "Task Name", "Category", "Priority", "Status",
            "Planned Start", "Planned End", "Actual Start", "Actual End",
            "Estimated (min)", "Actual (min)", "Completion %", "Notes",
        ])
        #expect(summary.freezeAt != nil)
        #expect(summary.autoFilter != nil)
        #expect(summary.conditionalFormats.contains { if case .dataBar = $0.rule { true } else { false } })
    }

    @Test("Each task appears once, with its actual time and delay reason")
    func taskRows() async throws {
        let (environment, monday) = try await seededEnvironment()
        let workbook = try await environment.export.workbook(for: .week(containing: monday))
        let rows = workbook.sheets[0].rows

        func text(_ cell: Cell) -> String {
            if case let .text(value) = cell.value { return value } else { return "" }
        }
        let titles = rows.compactMap { row -> String? in
            guard row.count > 2 else { return nil }
            let title = text(row[1])
            return title.isEmpty || title == "Task Name" ? nil : title
        }
        #expect(titles.count(where: { $0 == "Database health check" }) == 4)
        #expect(titles.contains("Upgrade staging cluster"))
        #expect(titles.contains("Evaluate alternative queue"))

        let delayedRow = try #require(rows.first { $0.count > 12 && text($0[1]) == "Upgrade staging cluster" })
        #expect(text(delayedRow[4]) == "Overdue")             // derived, not stored
        #expect(text(delayedRow[12]).contains("Vendor ticket still open"))
        #expect(text(delayedRow[12]).contains("Carried over 2"))
        if case let .integer(actual) = delayedRow[10].value {
            #expect(actual == 150)                             // 2h30 of real work
        } else {
            Issue.record("Actual duration should be a number")
        }
    }

    @Test("The Gantt sheet draws a planned bar and an actual bar per task")
    func ganttLayout() async throws {
        let (environment, monday) = try await seededEnvironment()
        let data = try await environment.export.reportData(for: .week(containing: monday))
        let sheet = ReportWorkbookBuilder(data: data, scale: .daily).build().sheets[3]

        // Seven day columns after the four label columns.
        let headerRow = try #require(sheet.rows.first { row in
            row.contains { if case .text("Task") = $0.value { true } else { false } }
        })
        #expect(headerRow.count == 4 + 7)

        func text(_ cell: Cell) -> String {
            if case let .text(value) = cell.value { return value } else { return "" }
        }
        let plannedRowIndex = try #require(sheet.rows.firstIndex { $0.count > 4 && text($0[0]) == "Upgrade staging cluster" })
        let plannedRow = sheet.rows[plannedRowIndex]
        let actualRow = sheet.rows[plannedRowIndex + 1]
        #expect(text(actualRow[3]) == "actual")

        // The task is planned Tue–Wed (deadline), so those columns carry a fill.
        let plannedFills = plannedRow.dropFirst(4).map(\.style.fillARGB)
        #expect(plannedFills[1] != nil)
        #expect(plannedFills[2] != nil)
        #expect(plannedFills[0] == nil)
        // It is open past its deadline, so the bar uses the delayed colour.
        #expect(plannedFills[1] == ReportStyles.delayedFill)

        // Real work happened on Tuesday only.
        let actualFills = actualRow.dropFirst(4).map(\.style.fillARGB)
        #expect(actualFills[1] == ReportStyles.actualFill)
        #expect(actualFills[2] != ReportStyles.actualFill)

        // Weekend columns are shaded, and the sheet is frozen under the header.
        #expect(plannedRow[4 + 5].style.fillARGB == ReportStyles.weekendFill)
        #expect(sheet.freezeAt?.column == 4)
        #expect(!sheet.merges.isEmpty)
    }

    @Test("Long ranges switch to a weekly timeline instead of hundreds of columns")
    func weeklyScale() async throws {
        let (environment, monday) = try await seededEnvironment()
        let data = try await environment.export.reportData(
            for: .custom(monday.value...(monday.value + 180))
        )
        let sheet = ReportWorkbookBuilder(data: data).build().sheets[3]
        let headerRow = try #require(sheet.rows.first { row in
            row.contains { if case .text("Task") = $0.value { true } else { false } }
        })
        #expect(headerRow.count < 4 + 40)
        #expect(headerRow.contains { if case let .text(value) = $0.value { value.hasPrefix("W") } else { false } })
    }

    @Test("The productivity sheet reports the totals the dashboard shows")
    func productivityNumbers() async throws {
        let (environment, monday) = try await seededEnvironment()
        let data = try await environment.export.reportData(for: .week(containing: monday))

        #expect(data.statistics.completedTasks == 4)
        #expect(data.statistics.cancelledTasks == 1)
        #expect(data.statistics.actualMinutes == 4 * 25 + 150)

        let sheet = ReportWorkbookBuilder(data: data).build().sheets[2]
        func label(_ row: [Cell]) -> String {
            if case let .text(value) = row.first?.value { return value } else { return "" }
        }
        let completedRow = try #require(sheet.rows.first { label($0) == "Completed" })
        if case let .integer(value) = completedRow[1].value {
            #expect(value == 4)
        } else {
            Issue.record("Completed count should be a number")
        }
        #expect(sheet.rows.contains { label($0) == "By category" })
        #expect(sheet.rows.contains { label($0) == "By priority" })
        #expect(sheet.rows.contains { label($0) == "Estimate accuracy" })
    }

    @Test("The work log is chronological and includes sessions, events and notes")
    func workLog() async throws {
        let (environment, monday) = try await seededEnvironment()
        let sheet = try await environment.export.workbook(for: .week(containing: monday)).sheets[1]

        func text(_ cell: Cell) -> String {
            if case let .text(value) = cell.value { return value } else { return "" }
        }
        let activities = sheet.rows.compactMap { row -> String? in
            guard row.count > 4 else { return nil }
            let value = text(row[4])
            return value == "Activity" || value.isEmpty ? nil : value
        }
        #expect(activities.contains("Worked"))
        #expect(activities.contains("Created"))
        #expect(activities.contains { $0.hasPrefix("Status") })

        let dates = sheet.rows.compactMap { row -> Date? in
            guard row.count > 1, case let .date(value) = row[0].value else { return nil }
            return value
        }
        #expect(dates == dates.sorted())
    }

    @Test("An empty range still produces a valid, readable workbook")
    func emptyExport() async throws {
        let environment = try await AppEnvironment.inMemory()
        let day = environment.timeSource.today.adding(days: -400)
        let workbook = try await environment.export.workbook(for: .day(day))
        #expect(workbook.sheets.count == 4)
        let data = workbook.data()
        #expect(data.count > 1_000)
        #expect(data.prefix(2) == Data([0x50, 0x4B]))
    }

    @Test("A large export completes and stays a sensible size")
    func largeExport() async throws {
        let clock = FixedTimeSource(now: Self.date("2026-03-06 17:00"), calendar: Self.calendar)
        let environment = try await AppEnvironment.inMemory(timeSource: clock)
        let start = Self.calendar.epochDay(for: Self.date("2025-12-01"))

        var tasks: [WorkTask] = []
        var sessions: [WorkSession] = []
        for offset in 0..<90 {
            let day = start.adding(days: offset)
            for index in 0..<8 {
                let at = Self.calendar.date(day: day, minutesFromMidnight: 8 * 60 + index * 45)
                let task = WorkTask(
                    title: "Task \(offset)-\(index)",
                    priority: Priority(rawValue: index % 4) ?? .medium,
                    status: .completed,
                    plannedDay: day,
                    estimatedMinutes: 30,
                    createdAt: at,
                    updatedAt: at,
                    completedAt: at.addingTimeInterval(1800)
                )
                tasks.append(task)
                sessions.append(WorkSession(taskID: task.id, startedAt: at, endedAt: at.addingTimeInterval(1800)))
            }
        }
        try await environment.stack.writer.commit(tasks: tasks, sessions: sessions)

        let workbook = try await environment.export.workbook(for: .all)
        let data = workbook.data()
        #expect(workbook.sheets[0].rows.count > 700)
        #expect(data.count > 10_000)
        #expect(data.count < 8_000_000)
    }

    @Test("The suggested file name says what the report is")
    func fileNaming() async throws {
        let clock = FixedTimeSource(now: Self.date("2026-03-06 17:00"), calendar: Self.calendar)
        let environment = try await AppEnvironment.inMemory(timeSource: clock)
        #expect(environment.export.suggestedFileName(for: .week(containing: clock.today))
            == "Kynora-Weekly-2026-03-06.xlsx")
        #expect(environment.export.suggestedFileName(for: .all) == "Kynora-History-2026-03-06.xlsx")
    }

    @Test("Exporting writes a file that can be opened again")
    func writesToDisk() async throws {
        let (environment, monday) = try await seededEnvironment()
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kynora-report-\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: url) }

        _ = try await environment.export.export(range: .week(containing: monday), to: url)
        let data = try Data(contentsOf: url)
        #expect(data.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
        #expect(data.count > 2_000)
    }
}

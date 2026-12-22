import Foundation
import Testing
@testable import Domain
@testable import Services
@testable import XLSXKit

/// The export must not depend on the language or region of the Mac it runs
/// on: the same records give the same workbook bytes everywhere.
@Suite("Export determinism")
struct ReportDeterminismTests {
    private static let timeZone = TimeZone(identifier: "Asia/Jakarta") ?? .gmt

    /// Same time zone and week rules; only the locale differs. Week rules are
    /// pinned because they are a property of the user's calendar (and so
    /// legitimately shape the report), not of text formatting.
    private static func calendar(locale identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: identifier)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar(locale: "en_US_POSIX").date(
            from: DateComponents(year: year, month: month, day: day, hour: hour)
        )!
    }

    /// A small fixed data set spanning a month boundary, so both the day
    /// labels and the month band of the Gantt are exercised.
    private static let tasks: [WorkTask] = {
        let posix = Self.calendar(locale: "en_US_POSIX")
        return (0..<6).map { offset in
            let start = date(2026, 3, 28 + offset, 9)
            return WorkTask(
                title: "Task \(offset)",
                priority: offset.isMultiple(of: 2) ? .high : .medium,
                status: offset < 3 ? .completed : .planned,
                plannedDay: posix.epochDay(for: start),
                scheduledStartMinutes: 9 * 60,
                estimatedMinutes: 30,
                createdAt: start,
                updatedAt: start,
                completedAt: offset < 3 ? start.addingTimeInterval(1800) : nil
            )
        }
    }()

    private static func reportData(calendar: Calendar) -> ReportData {
        let first = calendar.epochDay(for: date(2026, 3, 28))
        let range = first.value...first.adding(days: 6).value
        let analyzer = ProductivityAnalyzer(calendar: calendar, settings: .default)
        let generatedAt = date(2026, 4, 3, 17)
        return ReportData(
            range: range,
            rangeTitle: "Custom range report",
            generatedAt: generatedAt,
            calendar: calendar,
            settings: .default,
            tasks: tasks,
            sessionsByTask: [:],
            events: [],
            notes: [],
            categories: [:],
            plans: [:],
            statistics: analyzer.statistics(
                range: range, tasks: tasks, sessions: [], categories: [], now: generatedAt
            )
        )
    }

    private static func texts(in workbook: Workbook) -> [String] {
        workbook.sheets.flatMap(\.rows).flatMap { $0 }.compactMap { cell in
            if case let .text(value) = cell.value { value } else { nil }
        }
    }

    @Test("Indonesian and US locales produce byte-identical workbooks")
    func sameBytesAcrossLocales() {
        let modified = Self.date(2026, 4, 3, 17)
        let indonesian = ReportWorkbookBuilder(data: Self.reportData(calendar: Self.calendar(locale: "id_ID")))
            .build().data(modified: modified)
        let american = ReportWorkbookBuilder(data: Self.reportData(calendar: Self.calendar(locale: "en_US")))
            .build().data(modified: modified)
        #expect(indonesian == american)
    }

    @Test("Dates in the workbook are written in English, whatever the locale")
    func englishDateText() {
        let workbook = ReportWorkbookBuilder(data: Self.reportData(calendar: Self.calendar(locale: "id_ID")))
            .build()
        let texts = Self.texts(in: workbook)
        #expect(texts.contains("March 2026"))
        #expect(texts.contains("April 2026"))
        #expect(!texts.contains { $0.contains("Maret") })
        #expect(texts.contains { $0.contains("28 Mar 2026 to 3 Apr 2026") })
        #expect(workbook.title == "Custom range report — DaylOk")
    }

    @Test("Export formatting ignores the calendar's locale and system")
    func formattingIsFixed() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.locale = Locale(identifier: "th_TH")
        buddhist.timeZone = Self.timeZone
        let formatting = ReportFormatting(for: buddhist)
        let date = Self.date(2026, 3, 6, 12)

        #expect(date.formatted(formatting.isoDay) == "2026-03-06")
        #expect(date.formatted(formatting.monthYear) == "March 2026")
        #expect(date.formatted(formatting.dayMonthYear) == "6 Mar 2026")
        #expect(ReportFormatting.locale.identifier == "en_US_POSIX")
    }

    @Test("Formatting follows the data's time zone, not the machine's")
    func formattingUsesDataTimeZone() {
        // 23:30 UTC on 5 March is already 6 March in Jakarta.
        let lateEvening = Date(timeIntervalSince1970: 1_772_753_400)
        #expect(lateEvening.formatted(ReportFormatting(timeZone: .gmt).isoDay) == "2026-03-05")
        #expect(lateEvening.formatted(ReportFormatting(timeZone: Self.timeZone).isoDay) == "2026-03-06")
    }
}

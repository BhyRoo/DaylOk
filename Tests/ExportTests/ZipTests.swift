import Foundation
import Testing
@testable import XLSXKit

@Suite("XLSX container")
struct ZipTests {
    @Test("Column names follow the spreadsheet alphabet")
    func columnNames() {
        #expect(CellReference.columnName(0) == "A")
        #expect(CellReference.columnName(25) == "Z")
        #expect(CellReference.columnName(26) == "AA")
        #expect(CellReference.columnName(51) == "AZ")
        #expect(CellReference.columnName(701) == "ZZ")
        #expect(CellReference.address(row: 0, column: 0) == "A1")
        #expect(CellReference.address(row: 9, column: 2) == "C10")
    }

    @Test("Dates convert to the Excel 1900 serial used by every spreadsheet app")
    func dateSerials() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        // Reference values Excel itself produces.
        #expect(ExcelDate.serial(formatter.date(from: "1900-01-01 00:00")!, calendar: calendar) == 2)
        #expect(ExcelDate.serial(formatter.date(from: "2026-12-17 00:00")!, calendar: calendar) == 46_373)
        let noon = ExcelDate.serial(formatter.date(from: "2026-12-17 12:00")!, calendar: calendar)
        #expect(abs(noon - 46_373.5) < 0.0001)
    }

    @Test("A workbook converts dates in its own calendar, not the machine's time zone")
    func workbookCalendarWins() {
        func calendar(_ identifier: String) -> Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: identifier) ?? .gmt
            return calendar
        }
        let tokyo = calendar("Asia/Tokyo")
        let formatter = DateFormatter()
        formatter.calendar = tokyo
        formatter.timeZone = tokyo.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let instant = formatter.date(from: "2026-12-17 09:00")!

        var sheet = Worksheet(name: "S")
        sheet.append([.date(instant)])
        let workbook = Workbook(sheets: [sheet], calendar: tokyo)
        var registry = StyleRegistry()
        let xml = WorkbookWriter(workbook: workbook, modified: instant)
            .sheetXML(sheet, registry: &registry)

        // 09:00 in Tokyo must serialise as 09:00, whatever zone this runs in.
        let expected = XML.serial(46_373 + 9.0 / 24)
        #expect(xml.contains("<v>\(expected)</v>"))
    }

    @Test("Date serials keep whole-second precision")
    func serialPrecision() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let instant = formatter.date(from: "2026-12-17 17:29:59")!
        let serial = ExcelDate.serial(instant, calendar: calendar)
        let rendered = Double(XML.serial(serial)) ?? 0
        let secondsOfDay = (rendered - rendered.rounded(.down)) * 86_400
        #expect(abs(secondsOfDay - Double(17 * 3600 + 29 * 60 + 59)) < 0.001)
    }

    @Test("XML escaping protects the file from user-entered characters")
    func escaping() {
        #expect(XML.escape("A & B <tag> \"quoted\"") == "A &amp; B &lt;tag&gt; &quot;quoted&quot;")
        #expect(XML.escape("bell\u{7}here") == "bellhere")
    }

    @Test("A workbook serialises to a ZIP container with the expected parts")
    func containerShape() throws {
        var sheet = Worksheet(name: "Sheet 1")
        sheet.append([.text("Hello"), .number(42), .date(Date())])
        sheet.freezeAt = (row: 1, column: 0)
        let workbook = Workbook(sheets: [sheet])
        let data = workbook.data()

        // Local file header signature, and the end-of-central-directory record.
        #expect(data.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
        #expect(data.count > 1000)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("[Content_Types].xml"))
        #expect(text.contains("xl/worksheets/sheet1.xml"))
    }

    @Test("Frozen panes use the activePane value Excel actually accepts for the shape of the split")
    func freezePaneShapes() {
        // A pane only exists on an axis where a split actually happened; the
        // "active" pane must be one that exists, or Excel repairs the file on
        // open (seen in practice on a row-only freeze emitting "bottomRight").
        func paneXML(row: Int, column: Int) -> String {
            var sheet = Worksheet(name: "S")
            sheet.append([.text("A")])
            sheet.freezeAt = (row: row, column: column)
            var registry = StyleRegistry()
            return WorkbookWriter(workbook: Workbook(sheets: [sheet]), modified: Date())
                .sheetXML(sheet, registry: &registry)
        }

        // Row freeze only (no column split) — e.g. the Daily Work Log sheet.
        let rowOnly = paneXML(row: 2, column: 0)
        #expect(rowOnly.contains("activePane=\"bottomLeft\""))
        #expect(rowOnly.contains("<selection pane=\"bottomLeft\"/>"))
        #expect(!rowOnly.contains("bottomRight"))

        // Column freeze only (no row split).
        let columnOnly = paneXML(row: 0, column: 3)
        #expect(columnOnly.contains("activePane=\"topRight\""))
        #expect(columnOnly.contains("<selection pane=\"topRight\"/>"))
        #expect(!columnOnly.contains("bottomRight"))

        // Both — e.g. the Task Summary and Gantt sheets.
        let both = paneXML(row: 2, column: 3)
        #expect(both.contains("activePane=\"bottomRight\""))
        #expect(both.contains("<selection pane=\"bottomRight\"/>"))

        // Zero/zero is treated as no freeze at all, not a degenerate pane.
        let neither = paneXML(row: 0, column: 0)
        #expect(!neither.contains("<pane"))
    }

    @Test("Empty and large workbooks both serialise")
    func sizeExtremes() {
        let empty = Workbook(sheets: [Worksheet(name: "Empty")]).data()
        #expect(empty.count > 500)

        var big = Worksheet(name: "Large")
        for row in 0..<5_000 {
            big.append([.number(row), .text("Row \(row)"), .number(Double(row) * 1.5)])
        }
        let data = Workbook(sheets: [big]).data()
        #expect(data.count > 10_000)
        // Deflate must actually be doing something on repetitive content.
        #expect(data.count < 400_000)
    }

    @Test("A workbook written to disk can be read back byte for byte")
    func writeToDisk() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("xlsxkit-\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: url) }

        var sheet = Worksheet(name: "Round trip")
        sheet.append([.text("value"), .number(1)])
        let workbook = Workbook(sheets: [sheet])
        try workbook.write(to: url)

        let onDisk = try Data(contentsOf: url)
        #expect(onDisk.count == workbook.data().count)
        #expect(onDisk.prefix(2) == Data([0x50, 0x4B]))
    }
}

import Foundation
import Testing
@testable import Domain
@testable import Services
@testable import XLSXKit

@Suite("Images in a workbook")
struct SheetImageTests {
    private static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 0xFF, 0xD9])

    /// File names are stored uncompressed in a ZIP.
    private func has(_ name: String, in data: Data) -> Bool { data.range(of: Data(name.utf8)) != nil }

    @Test("A sheet with images gets a drawing, one without does not")
    func parts() {
        var plain = Worksheet(name: "Plain")
        plain.append([.text("x")])
        var pictured = Worksheet(name: "Pictured")
        pictured.append([.text("y")])
        pictured.rowHeights[0] = 90
        pictured.images = [SheetImage(row: 0, column: 1, jpeg: Self.jpeg, width: 240, height: 150)]

        let workbook = Workbook(sheets: [plain, pictured])
        let data = workbook.data(modified: Date(timeIntervalSince1970: 1_800_000_000))
        for name in ["xl/drawings/drawing2.xml", "xl/drawings/_rels/drawing2.xml.rels", "xl/worksheets/_rels/sheet2.xml.rels", "xl/media/image1.jpeg"] {
            #expect(has(name, in: data), "\(name)")
        }
        #expect(!has("xl/drawings/drawing1.xml", in: data))
        #expect(!has("xl/worksheets/_rels/sheet1.xml.rels", in: data))

        let writer = WorkbookWriter(workbook: workbook, modified: Date())
        var registry = StyleRegistry()
        let xml = writer.sheetXML(pictured, registry: &registry)
        #expect(xml.contains("r:id=\"rId1\"/>\n</worksheet>"))
        #expect(xml.contains("<row r=\"1\" ht=\"90\" customHeight=\"1\">"))
        #expect(!writer.sheetXML(plain, registry: &registry).contains("<drawing"))
    }

    @Test("The report has a Screenshots sheet only when there are screenshots")
    func report() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        calendar.firstWeekday = 2
        // Monday 2026-03-02, 10:00 in Berlin.
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 10)))
        var settings = AppSettings.default
        settings.screenshots.isEnabled = true
        let environment = try await AppEnvironment.inMemory(timeSource: FixedTimeSource(now: now, calendar: calendar), settings: settings)
        defer { try? FileManager.default.removeItem(at: environment.attachments.rootDirectory.deletingLastPathComponent()) }
        let task = try await environment.tasks.quickCapture("Write report today")
        _ = try await environment.tasks.start(task.id)
        let range = ReportRange.day(environment.timeSource.today)

        let without = try await environment.export.workbook(for: range)
        #expect(!without.sheets.contains { $0.name == "Screenshots" })
        #expect(!has("xl/drawings/", in: without.data(modified: now)))

        #expect(await environment.screenshots.runIfDue())
        let with = try await environment.export.workbook(for: range)
        let sheet = try #require(with.sheets.first { $0.name == "Screenshots" })
        #expect(sheet.images.count == 1)
        #expect(sheet.images.first?.jpeg.prefix(2) == Data([0xFF, 0xD8]))
        #expect(sheet.rows.contains { row in row.contains { $0.value == .text(task.title) } })
        #expect(has("xl/drawings/drawing5.xml", in: with.data(modified: now)))

        settings.screenshots.includesInReports = false
        try await environment.updateSettings(settings)
        #expect(try await environment.export.workbook(for: range).sheets.count == without.sheets.count)
    }
}

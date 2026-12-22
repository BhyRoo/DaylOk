import Foundation
import Testing
@testable import XLSXKit

@Suite("XLSX edge cases")
struct XLSXEdgeCaseTests {
    private func xml(for cells: [Cell], calendar: Calendar = Calendar(identifier: .gregorian)) -> String {
        var sheet = Worksheet(name: "S")
        sheet.append(cells)
        var registry = StyleRegistry()
        return WorkbookWriter(workbook: Workbook(sheets: [sheet], calendar: calendar), modified: Date())
            .sheetXML(sheet, registry: &registry)
    }

    @Test("NaN and infinity become empty cells instead of corrupting the file")
    func nonFiniteNumbers() {
        let output = xml(for: [.number(Double.nan), .number(Double.infinity), .number(-Double.infinity), .number(1.5)])
        #expect(output.contains("<c r=\"A1\" s=\"0\"/>"))
        #expect(output.contains("<c r=\"B1\" s=\"0\"/>"))
        #expect(output.contains("<c r=\"C1\" s=\"0\"/>"))
        #expect(output.contains("<v>1.500000</v>"))
        #expect(!output.lowercased().contains("nan"))
        #expect(!output.contains("inf"))

        let formula = xml(for: [Cell(.formula("A1/0", cached: .nan))])
        #expect(formula.contains("<f>A1/0</f></c>"))
        #expect(XML.number(.nan) == "0")
        #expect(XML.serial(.infinity) == "0")
    }

    @Test("Excel serials use the Gregorian calendar whatever the user's calendar is")
    func nonGregorianCalendar() {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "Asia/Bangkok") ?? .gmt
        let instant = gregorian.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 9))!
        let expected = ExcelDate.serial(instant, calendar: gregorian)
        #expect(abs(expected - (46_373 + 9.0 / 24)) < 0.000_001)

        for identifier in [Calendar.Identifier.buddhist, .japanese, .islamicUmmAlQura, .hebrew] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = gregorian.timeZone
            #expect(ExcelDate.serial(instant, calendar: calendar) == expected, "calendar \(identifier)")
        }
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = gregorian.timeZone
        #expect(xml(for: [.date(instant)], calendar: buddhist).contains("<v>\(XML.serial(expected))</v>"))
    }

    @Test("Quotes inside conditional-format text are doubled, then XML-escaped")
    func formulaQuoteEscaping() {
        #expect(Formula.stringLiteral(#"Say "hi""#) == #""Say ""hi""""#)
        #expect(Formula.stringLiteral("plain") == #""plain""#)

        var sheet = Worksheet(name: "S")
        sheet.append([.text("x")])
        sheet.conditionalFormats = [
            ConditionalFormat(
                range: CellRange(firstRow: 0, firstColumn: 0, lastRow: 0, lastColumn: 0),
                rule: .cellEquals(#"A "B" & C"#, DifferentialStyle(bold: true))
            ),
        ]
        var registry = StyleRegistry()
        let output = WorkbookWriter(workbook: Workbook(sheets: [sheet]), modified: Date())
            .sheetXML(sheet, registry: &registry)
        #expect(output.contains("<formula>&quot;A &quot;&quot;B&quot;&quot; &amp; C&quot;</formula>"))
    }

    @Test("Text longer than Excel's cell limit is truncated without splitting a character")
    func longText() {
        let short = String(repeating: "a", count: CellText.maximumLength)
        #expect(CellText.clamped(short) == short)

        let long = String(repeating: "a", count: CellText.maximumLength - 2) + String(repeating: "😀", count: 10)
        let clamped = CellText.clamped(long)
        #expect(clamped.utf16.count <= CellText.maximumLength)
        #expect(clamped.hasSuffix("…"))
        #expect(clamped.unicodeScalars.allSatisfy { !(0xD800...0xDFFF).contains($0.value) })

        let output = xml(for: [.text(String(repeating: "b", count: 40_000))])
        #expect(!output.contains(String(repeating: "b", count: CellText.maximumLength)))
        #expect(output.contains(String(repeating: "b", count: CellText.maximumLength - 1) + "…"))
    }
}

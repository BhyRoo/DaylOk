import Foundation

public struct Workbook: Sendable {
    public var sheets: [Worksheet]
    public var title: String
    public var creator: String
    /// Calendar used to convert dates into Excel serials. Spreadsheet dates are
    /// wall-clock values, so this must be the calendar the data was recorded
    /// in — not whatever time zone the exporting machine happens to be in.
    public var calendar: Calendar

    public init(
        sheets: [Worksheet] = [],
        title: String = "Kynora Report",
        creator: String = "Kynora",
        calendar: Calendar = .current
    ) {
        self.sheets = sheets
        self.title = title
        self.creator = creator
        self.calendar = calendar
    }

    public mutating func add(_ sheet: Worksheet) {
        sheets.append(sheet)
    }

    /// Serialises the workbook into .xlsx bytes.
    public func data(modified: Date = Date()) -> Data {
        WorkbookWriter(workbook: self, modified: modified).write()
    }

    public func write(to url: URL, modified: Date = Date()) throws {
        try data(modified: modified).write(to: url, options: .atomic)
    }
}

/// Serialises a `Workbook` into the OOXML parts of an .xlsx package.
struct WorkbookWriter {
    let workbook: Workbook
    let modified: Date

    func write() -> Data {
        var registry = StyleRegistry()
        // Style ids must be resolved before styles.xml is written.
        let sheetParts = workbook.sheets.map { sheet in sheetXML(sheet, registry: &registry) }

        var archive = ZipArchive(modified: modified)
        archive.add(contentTypes(), as: "[Content_Types].xml")
        archive.add(rootRelationships(), as: "_rels/.rels")
        archive.add(coreProperties(), as: "docProps/core.xml")
        archive.add(appProperties(), as: "docProps/app.xml")
        archive.add(workbookXML(), as: "xl/workbook.xml")
        archive.add(workbookRelationships(), as: "xl/_rels/workbook.xml.rels")
        archive.add(stylesXML(registry), as: "xl/styles.xml")
        for (index, part) in sheetParts.enumerated() {
            archive.add(part, as: "xl/worksheets/sheet\(index + 1).xml")
        }
        addDrawings(to: &archive)
        return archive.data()
    }

    /// Images: one drawing per sheet that has any, plus the files.
    private func addDrawings(to archive: inout ZipArchive) {
        let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let package = "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        var number = 0
        for (index, sheet) in workbook.sheets.enumerated() where !sheet.images.isEmpty {
            let drawing = "drawing\(index + 1).xml"
            var anchors = "", links = ""
            for (position, image) in sheet.images.enumerated() {
                number += 1
                archive.add(image.jpeg, as: "xl/media/image\(number).jpeg")
                let id = position + 1
                links += "<Relationship Id=\"rId\(id)\" Type=\"\(relationships)/image\" Target=\"../media/image\(number).jpeg\"/>"
                // 9525 EMU per pixel; a small offset keeps the cell border visible.
                let size = "cx=\"\(image.width * 9525)\" cy=\"\(image.height * 9525)\""
                anchors += "<xdr:oneCellAnchor><xdr:from><xdr:col>\(image.column)</xdr:col><xdr:colOff>19050</xdr:colOff>"
                    + "<xdr:row>\(image.row)</xdr:row><xdr:rowOff>19050</xdr:rowOff></xdr:from><xdr:ext \(size)/>"
                    + "<xdr:pic><xdr:nvPicPr><xdr:cNvPr id=\"\(id + 1)\" name=\"Image \(id)\"/><xdr:cNvPicPr/></xdr:nvPicPr>"
                    + "<xdr:blipFill><a:blip r:embed=\"rId\(id)\"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill>"
                    + "<xdr:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext \(size)/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></xdr:spPr>"
                    + "</xdr:pic><xdr:clientData/></xdr:oneCellAnchor>"
            }
            archive.add(header + "<xdr:wsDr xmlns:xdr=\"http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing\" "
                + "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"\(relationships)\">\(anchors)</xdr:wsDr>",
                as: "xl/drawings/\(drawing)")
            archive.add(header + package + links + "</Relationships>", as: "xl/drawings/_rels/\(drawing).rels")
            archive.add(header + package + "<Relationship Id=\"rId1\" Type=\"\(relationships)/drawing\" Target=\"../drawings/\(drawing)\"/></Relationships>",
                as: "xl/worksheets/_rels/sheet\(index + 1).xml.rels")
        }
    }

    // MARK: - Package parts

    private func contentTypes() -> String {
        let overrides = workbook.sheets.indices.map { index in
            "<Override PartName=\"/xl/worksheets/sheet\(index + 1).xml\" "
                + "ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }.joined() + workbook.sheets.enumerated().filter { !$0.element.images.isEmpty }.map { index, _ in
            "<Override PartName=\"/xl/drawings/drawing\(index + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.drawing+xml\"/>"
        }.joined()
        let jpeg = workbook.sheets.contains { !$0.images.isEmpty } ? "\n<Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/>" : ""
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>\(jpeg)
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
        <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
        <Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>
        \(overrides)
        </Types>
        """
    }

    private func rootRelationships() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
        <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>
        </Relationships>
        """
    }

    private func coreProperties() -> String {
        let formatter = ISO8601DateFormatter()
        let timestamp = formatter.string(from: modified)
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" \
        xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" \
        xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
        <dc:title>\(XML.escape(workbook.title))</dc:title>
        <dc:creator>\(XML.escape(workbook.creator))</dc:creator>
        <cp:lastModifiedBy>\(XML.escape(workbook.creator))</cp:lastModifiedBy>
        <dcterms:created xsi:type="dcterms:W3CDTF">\(timestamp)</dcterms:created>
        <dcterms:modified xsi:type="dcterms:W3CDTF">\(timestamp)</dcterms:modified>
        </cp:coreProperties>
        """
    }

    private func appProperties() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties" \
        xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes">
        <Application>Kynora</Application>
        </Properties>
        """
    }

    private func workbookXML() -> String {
        let sheets = workbook.sheets.enumerated().map { index, sheet in
            "<sheet name=\"\(XML.escape(sheet.name))\" sheetId=\"\(index + 1)\" r:id=\"rId\(index + 1)\"/>"
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <workbookPr date1904="false"/>
        <sheets>\(sheets)</sheets>
        </workbook>
        """
    }

    private func workbookRelationships() -> String {
        var relationships = workbook.sheets.indices.map { index in
            "<Relationship Id=\"rId\(index + 1)\" "
                + "Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" "
                + "Target=\"worksheets/sheet\(index + 1).xml\"/>"
        }
        relationships.append(
            "<Relationship Id=\"rId\(workbook.sheets.count + 1)\" "
                + "Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" "
                + "Target=\"styles.xml\"/>"
        )
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(relationships.joined())</Relationships>
        """
    }

    // MARK: - styles.xml

    private func stylesXML(_ registry: StyleRegistry) -> String {
        let styles = registry.styles

        var numberFormats: [String: Int] = [:]
        var numberFormatXML = ""
        var nextFormatID = 164
        for style in styles {
            guard let code = style.numberFormat, numberFormats[code] == nil else { continue }
            numberFormats[code] = nextFormatID
            numberFormatXML += "<numFmt numFmtId=\"\(nextFormatID)\" formatCode=\"\(XML.escape(code))\"/>"
            nextFormatID += 1
        }

        var fonts: [String] = []
        var fills: [String] = ["<fill><patternFill patternType=\"none\"/></fill>",
                               "<fill><patternFill patternType=\"gray125\"/></fill>"]
        var borders: [String] = ["<border><left/><right/><top/><bottom/><diagonal/></border>"]
        var fontIndex: [String: Int] = [:]
        var fillIndex: [String: Int] = [:]
        var borderIndex: [String: Int] = [:]
        var cellXFs: [String] = []

        for style in styles {
            let fontXML = "<font><sz val=\"\(XML.number(style.fontSize))\"/>"
                + (style.bold ? "<b/>" : "")
                + (style.italic ? "<i/>" : "")
                + "<color rgb=\"\(style.fontColorARGB)\"/><name val=\"\(XML.escape(style.fontName))\"/></font>"
            let fontID: Int
            if let existing = fontIndex[fontXML] {
                fontID = existing
            } else {
                fonts.append(fontXML)
                fontID = fonts.count - 1
                fontIndex[fontXML] = fontID
            }

            var fillID = 0
            if let fill = style.fillARGB {
                let fillXML = "<fill><patternFill patternType=\"solid\"><fgColor rgb=\"\(fill)\"/>"
                    + "<bgColor indexed=\"64\"/></patternFill></fill>"
                if let existing = fillIndex[fillXML] {
                    fillID = existing
                } else {
                    fills.append(fillXML)
                    fillID = fills.count - 1
                    fillIndex[fillXML] = fillID
                }
            }

            var borderID = 0
            if style.border.style != .none {
                let side = "<\("%@") style=\"\(style.border.style.rawValue)\"><color rgb=\"\(style.border.colorARGB)\"/></\("%@")>"
                let borderXML = "<border>"
                    + ["left", "right", "top", "bottom"].map {
                        side.replacingOccurrences(of: "%@", with: $0)
                    }.joined()
                    + "<diagonal/></border>"
                if let existing = borderIndex[borderXML] {
                    borderID = existing
                } else {
                    borders.append(borderXML)
                    borderID = borders.count - 1
                    borderIndex[borderXML] = borderID
                }
            }

            let numberFormatID = style.numberFormat.flatMap { numberFormats[$0] } ?? 0
            var alignment = ""
            if style.horizontal != nil || style.vertical != nil || style.wrapText || style.textRotation != 0 {
                var attributes = ""
                if let horizontal = style.horizontal { attributes += " horizontal=\"\(horizontal.rawValue)\"" }
                if let vertical = style.vertical { attributes += " vertical=\"\(vertical.rawValue)\"" }
                if style.wrapText { attributes += " wrapText=\"1\"" }
                if style.textRotation != 0 { attributes += " textRotation=\"\(style.textRotation)\"" }
                alignment = "<alignment\(attributes)/>"
            }

            cellXFs.append(
                "<xf numFmtId=\"\(numberFormatID)\" fontId=\"\(fontID)\" fillId=\"\(fillID)\" borderId=\"\(borderID)\" xfId=\"0\""
                    + " applyFont=\"1\" applyFill=\"1\" applyBorder=\"1\""
                    + (numberFormatID != 0 ? " applyNumberFormat=\"1\"" : "")
                    + (alignment.isEmpty ? "/>" : " applyAlignment=\"1\">\(alignment)</xf>")
            )
        }

        let dxfs = registry.differentialStyles.map { style -> String in
            var xml = "<dxf>"
            if style.fontColorARGB != nil || style.bold {
                xml += "<font>" + (style.bold ? "<b/>" : "")
                    + (style.fontColorARGB.map { "<color rgb=\"\($0)\"/>" } ?? "") + "</font>"
            }
            if let fill = style.fillARGB {
                xml += "<fill><patternFill><bgColor rgb=\"\(fill)\"/></patternFill></fill>"
            }
            return xml + "</dxf>"
        }.joined()

        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        \(numberFormatXML.isEmpty ? "" : "<numFmts count=\"\(numberFormats.count)\">\(numberFormatXML)</numFmts>")
        <fonts count="\(fonts.count)">\(fonts.joined())</fonts>
        <fills count="\(fills.count)">\(fills.joined())</fills>
        <borders count="\(borders.count)">\(borders.joined())</borders>
        <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
        <cellXfs count="\(cellXFs.count)">\(cellXFs.joined())</cellXfs>
        <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
        \(dxfs.isEmpty ? "<dxfs count=\"0\"/>" : "<dxfs count=\"\(registry.differentialStyles.count)\">\(dxfs)</dxfs>")
        </styleSheet>
        """
    }

    // MARK: - sheet XML

    /// Internal rather than private so tests can assert on the emitted XML
    /// without inflating the ZIP container.
    func sheetXML(_ sheet: Worksheet, registry: inout StyleRegistry) -> String {
        var rowsXML = ""
        for (rowIndex, cells) in sheet.rows.enumerated() {
            guard !cells.isEmpty else {
                rowsXML += "<row r=\"\(rowIndex + 1)\"/>"
                continue
            }
            var cellsXML = ""
            for (columnIndex, cell) in cells.enumerated() {
                let styleID = registry.identifier(for: cell.style)
                let reference = CellReference.address(row: rowIndex, column: columnIndex)
                cellsXML += cellXML(cell, reference: reference, styleID: styleID)
            }
            let height = (sheet.rowHeights[rowIndex] ?? sheet.defaultRowHeight).map { " ht=\"\(XML.number($0))\" customHeight=\"1\"" } ?? ""
            rowsXML += "<row r=\"\(rowIndex + 1)\"\(height)>\(cellsXML)</row>"
        }

        var colsXML = ""
        if !sheet.columnWidths.isEmpty {
            colsXML = "<cols>" + sheet.columnWidths.map {
                "<col min=\"\($0.firstColumn + 1)\" max=\"\($0.lastColumn + 1)\" width=\"\(XML.number($0.width))\" customWidth=\"1\"/>"
            }.joined() + "</cols>"
        }

        var paneXML = ""
        if let freeze = sheet.freezeAt, freeze.row > 0 || freeze.column > 0 {
            // The "active" pane only exists where a split actually happened on
            // that axis: with no column split there is no right-hand pane, and
            // with no row split there is no bottom pane. Always emitting
            // "bottomRight" (as earlier versions did) produces a `<pane>` Excel
            // considers invalid whenever a sheet freezes only rows or only
            // columns — e.g. the Daily Work Log sheet, which freezes its
            // header row but no column — and Excel repairs the file on open.
            let activePane: String = switch (freeze.column > 0, freeze.row > 0) {
            case (true, true): "bottomRight"
            case (false, true): "bottomLeft"
            case (true, false): "topRight"
            case (false, false): "topLeft"
            }
            let topLeft = CellReference.address(row: freeze.row, column: freeze.column)
            paneXML = "<pane xSplit=\"\(freeze.column)\" ySplit=\"\(freeze.row)\" topLeftCell=\"\(topLeft)\" "
                + "activePane=\"\(activePane)\" state=\"frozen\"/><selection pane=\"\(activePane)\"/>"
        }

        let mergesXML = sheet.merges.isEmpty ? "" :
            "<mergeCells count=\"\(sheet.merges.count)\">"
                + sheet.merges.map { "<mergeCell ref=\"\($0.reference)\"/>" }.joined()
                + "</mergeCells>"

        var conditionalXML = ""
        for (index, format) in sheet.conditionalFormats.enumerated() {
            conditionalXML += "<conditionalFormatting sqref=\"\(format.range.reference)\">"
                + ruleXML(format.rule, priority: index + 1, registry: &registry)
                + "</conditionalFormatting>"
        }

        let autoFilterXML = sheet.autoFilter.map { "<autoFilter ref=\"\($0.reference)\"/>" } ?? ""

        let drawing = sheet.images.isEmpty ? "" :
            "\n<drawing xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" r:id=\"rId1\"/>"
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <sheetViews><sheetView workbookViewId="0" showGridLines="\(sheet.showGridlines ? 1 : 0)">\(paneXML)</sheetView></sheetViews>
        <sheetFormatPr defaultRowHeight="15"/>
        \(colsXML)
        <sheetData>\(rowsXML)</sheetData>
        \(autoFilterXML)
        \(mergesXML)
        \(conditionalXML)
        <pageMargins left="0.5" right="0.5" top="0.6" bottom="0.6" header="0.3" footer="0.3"/>\(drawing)
        </worksheet>
        """
    }

    private func cellXML(_ cell: Cell, reference: String, styleID: Int) -> String {
        switch cell.value {
        case .empty:
            return "<c r=\"\(reference)\" s=\"\(styleID)\"/>"
        case let .text(value):
            return "<c r=\"\(reference)\" s=\"\(styleID)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">"
                + XML.escape(CellText.clamped(value)) + "</t></is></c>"
        case let .number(value):
            // Excel has no representation for NaN or infinity; writing "nan"
            // makes it refuse the whole file. An empty cell is the honest value.
            guard value.isFinite else { return "<c r=\"\(reference)\" s=\"\(styleID)\"/>" }
            return "<c r=\"\(reference)\" s=\"\(styleID)\"><v>\(XML.number(value))</v></c>"
        case let .integer(value):
            return "<c r=\"\(reference)\" s=\"\(styleID)\"><v>\(value)</v></c>"
        case let .date(value):
            return "<c r=\"\(reference)\" s=\"\(styleID)\"><v>"
                + XML.serial(ExcelDate.serial(value, calendar: workbook.calendar)) + "</v></c>"
        case let .boolean(value):
            return "<c r=\"\(reference)\" s=\"\(styleID)\" t=\"b\"><v>\(value ? 1 : 0)</v></c>"
        case let .formula(formula, cached):
            let cachedXML = cached.flatMap { $0.isFinite ? "<v>\(XML.number($0))</v>" : nil } ?? ""
            return "<c r=\"\(reference)\" s=\"\(styleID)\"><f>\(XML.escape(formula))</f>\(cachedXML)</c>"
        }
    }

    private func ruleXML(_ rule: ConditionalRule, priority: Int, registry: inout StyleRegistry) -> String {
        switch rule {
        case let .dataBar(color):
            return "<cfRule type=\"dataBar\" priority=\"\(priority)\"><dataBar>"
                + "<cfvo type=\"num\" val=\"0\"/><cfvo type=\"num\" val=\"100\"/>"
                + "<color rgb=\"\(color)\"/></dataBar></cfRule>"
        case let .colorScale(minimum, maximum):
            return "<cfRule type=\"colorScale\" priority=\"\(priority)\"><colorScale>"
                + "<cfvo type=\"min\"/><cfvo type=\"max\"/>"
                + "<color rgb=\"\(minimum)\"/><color rgb=\"\(maximum)\"/></colorScale></cfRule>"
        case let .cellEquals(value, style):
            let dxfID = registry.differentialIdentifier(for: style)
            return "<cfRule type=\"cellIs\" dxfId=\"\(dxfID)\" priority=\"\(priority)\" operator=\"equal\">"
                + "<formula>\(XML.escape(Formula.stringLiteral(value)))</formula></cfRule>"
        case let .cellGreaterThan(value, style):
            let dxfID = registry.differentialIdentifier(for: style)
            return "<cfRule type=\"cellIs\" dxfId=\"\(dxfID)\" priority=\"\(priority)\" operator=\"greaterThan\">"
                + "<formula>\(XML.number(value))</formula></cfRule>"
        case let .cellLessThan(value, style):
            let dxfID = registry.differentialIdentifier(for: style)
            return "<cfRule type=\"cellIs\" dxfId=\"\(dxfID)\" priority=\"\(priority)\" operator=\"lessThan\">"
                + "<formula>\(XML.number(value))</formula></cfRule>"
        }
    }
}

enum XML {
    static func escape(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.count)
        for character in value.unicodeScalars {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            // Control characters are illegal in XML 1.0; drop them rather than
            // emitting a file Excel will refuse to open.
            case let scalar where scalar.value < 0x20 && scalar != "\n" && scalar != "\t":
                continue
            default: result.unicodeScalars.append(character)
            }
        }
        return result
    }

    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded(), abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(format: "%.6f", value)
    }

    /// Date serials need far more precision than a display number: six
    /// decimals of a day is only ~0.09 s, which is enough to round a timestamp
    /// to the wrong second.
    static func serial(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded() { return String(Int64(value)) }
        var text = String(format: "%.9f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}

public enum ExcelDate {
    /// Excel's 1900 date system counts days from 1899-12-30 and treats dates as
    /// wall-clock values, so the conversion is done on calendar components
    /// rather than on an absolute time interval.
    ///
    /// Only the calendar's time zone is used: the serial is defined on the
    /// proleptic Gregorian calendar, so a Buddhist or Japanese user calendar
    /// must not leak its own year numbering into the result.
    public static func serial(_ date: Date, calendar: Calendar = .current) -> Double {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let components = gregorian.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date
        )
        let days = daysFromEpoch(year: components.year ?? 1970, month: components.month ?? 1, day: components.day ?? 1)
        let secondsOfDay = (components.hour ?? 0) * 3600 + (components.minute ?? 0) * 60 + (components.second ?? 0)
        return Double(days) + Double(secondsOfDay) / 86_400
    }

    /// Days from 1899-12-30 to the given proleptic Gregorian date.
    private static func daysFromEpoch(year: Int, month: Int, day: Int) -> Int {
        func julian(_ year: Int, _ month: Int, _ day: Int) -> Int {
            let a = (14 - month) / 12
            let y = year + 4800 - a
            let m = month + 12 * a - 3
            return day + (153 * m + 2) / 5 + 365 * y + y / 4 - y / 100 + y / 400 - 32_045
        }
        return julian(year, month, day) - julian(1899, 12, 30)
    }
}

/// Helpers for building spreadsheet formulas safely.
public enum Formula {
    /// A formula string literal: wrapped in quotes with embedded quotes
    /// doubled, as Excel's grammar requires. XML escaping is separate.
    public static func stringLiteral(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// Text cell limits.
public enum CellText {
    /// Excel refuses to open files with a cell longer than this many UTF-16 units.
    public static let maximumLength = 32_767

    /// `value`, truncated (with a trailing ellipsis) to fit in one cell
    /// without splitting a character.
    public static func clamped(_ value: String) -> String {
        guard value.utf16.count > maximumLength else { return value }
        let ellipsis = "…"
        let budget = maximumLength - ellipsis.utf16.count
        var used = 0
        var result = ""
        for character in value {
            let size = character.utf16.count
            if used + size > budget { break }
            used += size
            result.append(character)
        }
        return result + ellipsis
    }
}

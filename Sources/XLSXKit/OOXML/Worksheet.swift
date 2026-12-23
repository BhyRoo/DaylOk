import Foundation

public enum CellValue: Hashable, Sendable {
    case empty
    case text(String)
    case number(Double)
    case integer(Int)
    case date(Date)
    case boolean(Bool)
    case formula(String, cached: Double?)
}

public struct Cell: Hashable, Sendable {
    public var value: CellValue
    public var style: CellStyle

    public init(_ value: CellValue, style: CellStyle = .default) {
        self.value = value
        self.style = style
    }

    public static func text(_ value: String, style: CellStyle = .default) -> Cell {
        Cell(.text(value), style: style)
    }

    public static func number(_ value: Int, style: CellStyle = .default) -> Cell {
        Cell(.integer(value), style: style)
    }

    public static func number(_ value: Double, style: CellStyle = .default) -> Cell {
        Cell(.number(value), style: style)
    }

    public static func date(_ value: Date, style: CellStyle = .default) -> Cell {
        Cell(.date(value), style: style)
    }

    public static func blank(style: CellStyle) -> Cell {
        Cell(.empty, style: style)
    }
}

public struct ColumnWidth: Hashable, Sendable {
    public var firstColumn: Int
    public var lastColumn: Int
    public var width: Double

    public init(firstColumn: Int, lastColumn: Int, width: Double) {
        self.firstColumn = firstColumn
        self.lastColumn = lastColumn
        self.width = width
    }
}

public struct CellRange: Hashable, Sendable {
    public var firstRow: Int
    public var firstColumn: Int
    public var lastRow: Int
    public var lastColumn: Int

    public init(firstRow: Int, firstColumn: Int, lastRow: Int, lastColumn: Int) {
        self.firstRow = firstRow
        self.firstColumn = firstColumn
        self.lastRow = lastRow
        self.lastColumn = lastColumn
    }

    public var reference: String {
        "\(CellReference.address(row: firstRow, column: firstColumn)):\(CellReference.address(row: lastRow, column: lastColumn))"
    }
}

public enum ConditionalRule: Hashable, Sendable {
    case dataBar(colorARGB: String)
    case colorScale(minARGB: String, maxARGB: String)
    case cellEquals(String, DifferentialStyle)
    case cellGreaterThan(Double, DifferentialStyle)
    case cellLessThan(Double, DifferentialStyle)
}

public struct ConditionalFormat: Hashable, Sendable {
    public var range: CellRange
    public var rule: ConditionalRule

    public init(range: CellRange, rule: ConditionalRule) {
        self.range = range
        self.rule = rule
    }
}

/// A JPEG placed with its top left corner in a cell. Size in pixels.
public struct SheetImage: Hashable, Sendable {
    public var row: Int
    public var column: Int
    public var jpeg: Data
    public var width: Int
    public var height: Int

    public init(row: Int, column: Int, jpeg: Data, width: Int, height: Int) {
        self.row = row
        self.column = column
        self.jpeg = jpeg
        self.width = width
        self.height = height
    }
}

public struct Worksheet: Sendable {
    public var name: String
    public var rows: [[Cell]] = []
    public var columnWidths: [ColumnWidth] = []
    public var merges: [CellRange] = []
    public var conditionalFormats: [ConditionalFormat] = []
    /// Rows/columns above and left of this cell stay visible while scrolling.
    public var freezeAt: (row: Int, column: Int)?
    public var autoFilter: CellRange?
    public var defaultRowHeight: Double?
    /// Heights in points of single rows.
    public var rowHeights: [Int: Double] = [:]
    public var images: [SheetImage] = []
    public var showGridlines: Bool = true

    public init(name: String) {
        self.name = name
    }

    public mutating func append(_ cells: [Cell]) {
        rows.append(cells)
    }

    public mutating func appendBlankRow() {
        rows.append([])
    }
}

public enum CellReference {
    /// 0-indexed row/column → "A1" style address.
    public static func address(row: Int, column: Int) -> String {
        "\(columnName(column))\(row + 1)"
    }

    public static func columnName(_ column: Int) -> String {
        var value = column
        var name = ""
        repeat {
            name = String(UnicodeScalar(UInt8(65 + value % 26))) + name
            value = value / 26 - 1
        } while value >= 0
        return name
    }
}

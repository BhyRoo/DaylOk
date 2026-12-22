import Foundation
import XLSXKit
import Domain

/// One place where the look of every exported sheet is defined.
enum ReportStyles {
    static let ink = "FF1D1D1F"
    static let muted = "FF6E6E73"
    static let headerFill = "FF1F3A5F"
    static let bandFill = "FFF2F5F9"
    static let weekendFill = "FFE9ECF2"
    static let todayFill = "FFFFF3C4"
    static let gridline = "FFD6DBE3"

    static let title = CellStyle(fontSize: 16, bold: true, fontColorARGB: ink)
    static let subtitle = CellStyle(fontSize: 10, fontColorARGB: muted)
    static let sectionTitle = CellStyle(fontSize: 12, bold: true, fontColorARGB: ink)

    static let header = CellStyle(
        bold: true,
        fontColorARGB: "FFFFFFFF",
        fillARGB: headerFill,
        horizontal: .center,
        vertical: .center,
        wrapText: true,
        border: Border(style: .thin, colorARGB: headerFill)
    )

    static let cell = CellStyle(border: Border(style: .thin, colorARGB: gridline))
    static let cellWrapped = cell.with { $0.wrapText = true; $0.vertical = .top }
    static let cellCentered = cell.with { $0.horizontal = .center }
    static let cellBold = cell.with { $0.bold = true }
    static let number = cell.with { $0.horizontal = .right; $0.numberFormat = "0" }
    static let decimal = cell.with { $0.horizontal = .right; $0.numberFormat = "0.0" }
    static let percent = cell.with { $0.horizontal = .center; $0.numberFormat = "0\"%\"" }
    static let date = cell.with { $0.horizontal = .center; $0.numberFormat = "yyyy-mm-dd" }
    static let dateTime = cell.with { $0.horizontal = .center; $0.numberFormat = "yyyy-mm-dd hh:mm" }
    static let time = cell.with { $0.horizontal = .center; $0.numberFormat = "hh:mm" }
    static let metricLabel = CellStyle(bold: true, fontColorARGB: ink, border: Border(style: .thin, colorARGB: gridline))

    static func priorityFill(_ priority: Priority) -> String {
        switch priority {
        case .critical: "FFFF453A"
        case .high: "FFFF9F0A"
        case .medium: "FF0A84FF"
        case .low: "FF98989D"
        }
    }

    static let completedFill = "FF30D158"
    static let delayedFill = "FFFF3B30"
    static let actualFill = "FF1F3A5F"

    static func bar(_ argb: String) -> CellStyle {
        CellStyle(fillARGB: argb, border: Border(style: .hair, colorARGB: "FFFFFFFF"))
    }

    static func ganttBackground(isWeekend: Bool, isToday: Bool) -> CellStyle {
        CellStyle(
            fillARGB: isToday ? todayFill : (isWeekend ? weekendFill : nil),
            border: Border(style: .hair, colorARGB: gridline)
        )
    }

    static func legendSwatch(_ argb: String) -> CellStyle {
        CellStyle(fillARGB: argb, border: Border(style: .thin, colorARGB: gridline))
    }
}

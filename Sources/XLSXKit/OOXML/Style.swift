import Foundation

public enum HorizontalAlignment: String, Hashable, Sendable {
    case left, center, right
}

public enum VerticalAlignment: String, Hashable, Sendable {
    case top, center, bottom
}

public enum BorderStyle: String, Hashable, Sendable {
    case none, thin, medium, hair
}

public struct Border: Hashable, Sendable {
    public var style: BorderStyle
    public var colorARGB: String

    public init(style: BorderStyle = .none, colorARGB: String = "FFD0D0D0") {
        self.style = style
        self.colorARGB = colorARGB
    }

    public static let none = Border()
    public static let thin = Border(style: .thin)
}

/// A cell's visual formatting. Values are deduplicated by the registry, so the
/// writer emits each distinct font/fill/border exactly once.
public struct CellStyle: Hashable, Sendable {
    public var fontName: String
    public var fontSize: Double
    public var bold: Bool
    public var italic: Bool
    public var fontColorARGB: String
    public var fillARGB: String?
    public var horizontal: HorizontalAlignment?
    public var vertical: VerticalAlignment?
    public var wrapText: Bool
    public var textRotation: Int
    public var border: Border
    public var numberFormat: String?

    public init(
        fontName: String = "Calibri",
        fontSize: Double = 11,
        bold: Bool = false,
        italic: Bool = false,
        fontColorARGB: String = "FF1D1D1F",
        fillARGB: String? = nil,
        horizontal: HorizontalAlignment? = nil,
        vertical: VerticalAlignment? = nil,
        wrapText: Bool = false,
        textRotation: Int = 0,
        border: Border = .none,
        numberFormat: String? = nil
    ) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.bold = bold
        self.italic = italic
        self.fontColorARGB = fontColorARGB
        self.fillARGB = fillARGB
        self.horizontal = horizontal
        self.vertical = vertical
        self.wrapText = wrapText
        self.textRotation = textRotation
        self.border = border
        self.numberFormat = numberFormat
    }

    public static let `default` = CellStyle()

    public func with(_ transform: (inout CellStyle) -> Void) -> CellStyle {
        var copy = self
        transform(&copy)
        return copy
    }
}

/// Deduplicating registry that turns `CellStyle` values into the indexed
/// font/fill/border/xf tables that styles.xml requires.
struct StyleRegistry {
    private(set) var styles: [CellStyle] = [.default]
    private var index: [CellStyle: Int] = [.default: 0]
    private(set) var differentialStyles: [DifferentialStyle] = []

    mutating func identifier(for style: CellStyle) -> Int {
        if let existing = index[style] { return existing }
        styles.append(style)
        let identifier = styles.count - 1
        index[style] = identifier
        return identifier
    }

    mutating func differentialIdentifier(for style: DifferentialStyle) -> Int {
        if let existing = differentialStyles.firstIndex(of: style) { return existing }
        differentialStyles.append(style)
        return differentialStyles.count - 1
    }
}

/// A conditional-formatting style (OOXML `dxf`): only the properties that
/// override the cell's own formatting.
public struct DifferentialStyle: Hashable, Sendable {
    public var fillARGB: String?
    public var fontColorARGB: String?
    public var bold: Bool

    public init(fillARGB: String? = nil, fontColorARGB: String? = nil, bold: Bool = false) {
        self.fillARGB = fillARGB
        self.fontColorARGB = fontColorARGB
        self.bold = bold
    }
}

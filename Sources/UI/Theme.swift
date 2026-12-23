import SwiftUI
import Domain

/// Visual constants. Kept in one place so the app reads as one piece of
/// software rather than a pile of screens.
public enum Theme {
    public enum Metrics {
        public static let cardCorner: CGFloat = 12
        public static let cardPadding: CGFloat = 16
        public static let gutter: CGFloat = 20
        public static let rowSpacing: CGFloat = 8
        public static let sectionSpacing: CGFloat = 22
    }

    /// Kynora's purple-blue, a little lighter on dark backgrounds.
    public static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.545, green: 0.502, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.404, green: 0.345, blue: 0.925, alpha: 1)
    })

    /// Hairline separator that works in both appearances.
    public static let hairline = Color.primary.opacity(0.08)
    public static let cardBackground = Color(nsColor: .controlBackgroundColor)
    public static let subtleBackground = Color.primary.opacity(0.04)

    // MARK: - Semantic colours
    //
    // Every tint the UI uses lives here, named for what it *means* rather than
    // what it looks like, so a view never carries a hard-coded hex value.

    /// Done, on track, allowed — anything that went right.
    public static let success = Color(hex: Hex.green)
    /// Needs a look soon: delayed work, a planned line, a blocked permission.
    public static let warning = Color(hex: Hex.orange)
    /// Overdue, over capacity, a scheduling clash, a running session.
    public static let danger = Color(hex: Hex.red)
    /// Due soon but not late yet.
    public static let caution = Color(hex: Hex.yellow)
    /// Time actually logged, as opposed to time planned.
    public static let loggedTime = Color(hex: Hex.purple)
    /// Default for medium-priority work.
    public static let informational = Color(hex: Hex.blue)
    /// Low-priority and otherwise unremarkable work.
    public static let neutral = Color(hex: Hex.grey)

    /// The raw values behind the semantic colours. Categories are stored as
    /// "#RRGGBB" strings, so these are kept in the same form.
    public enum Hex {
        public static let blue = "#0A84FF"
        public static let indigo = "#5E5CE6"
        public static let teal = "#30B0C7"
        public static let orange = "#FF9F0A"
        public static let green = "#30D158"
        public static let brightGreen = "#32D74B"
        public static let pink = "#FF375F"
        public static let brown = "#AC8E68"
        public static let purple = "#BF5AF2"
        public static let red = "#FF453A"
        public static let yellow = "#FFD60A"
        public static let grey = "#8E8E93"
    }

    /// Colours offered when creating a category, with names for VoiceOver.
    public static let categoryPalette: [(name: String, hex: String)] = [
        ("Blue", Hex.blue), ("Indigo", Hex.indigo), ("Teal", Hex.teal),
        ("Orange", Hex.orange), ("Green", Hex.brightGreen), ("Pink", Hex.pink),
        ("Brown", Hex.brown), ("Purple", Hex.purple), ("Red", Hex.red),
        ("Grey", Hex.grey),
    ]
}

extension Color {
    /// Parses "#RRGGBB" (the form categories are stored in).
    init(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("#") { value.removeFirst() }
        let number = UInt64(value, radix: 16) ?? 0x8E8E93 // Theme.Hex.grey
        self.init(
            .sRGB,
            red: Double((number >> 16) & 0xFF) / 255,
            green: Double((number >> 8) & 0xFF) / 255,
            blue: Double(number & 0xFF) / 255,
            opacity: 1
        )
    }
}

extension Priority {
    public var color: Color {
        switch self {
        case .critical: Theme.danger
        case .high: Theme.warning
        case .medium: Theme.informational
        case .low: Theme.neutral
        }
    }
}

extension TaskHealth {
    public var color: Color {
        switch self {
        case .overdue: Theme.danger
        case .delayed: Theme.warning
        case .dueSoon: Theme.caution
        case .onTrack: Theme.success
        case .done: Color.secondary
        }
    }

    public var label: String {
        switch self {
        case .overdue: "Overdue"
        case .delayed: "Delayed"
        case .dueSoon: "Due soon"
        case .onTrack: "On track"
        case .done: "Done"
        }
    }
}

extension PlanWarning.Severity {
    public var color: Color {
        switch self {
        case .critical: Theme.danger
        case .caution: Theme.warning
        case .info: Color.secondary
        }
    }

    public var symbolName: String {
        switch self {
        case .critical: "exclamationmark.octagon.fill"
        case .caution: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        }
    }
}

/// Minutes rendered the way a person reads them: "1h 30m", not "90".
public func formatMinutes(_ minutes: Int) -> String {
    WorkloadPlanner.format(minutes)
}

/// "1 task" / "3 tasks", via Foundation's automatic grammar agreement so a
/// String Catalog can localise the plural rules later without code changes.
public func formatTaskCount(_ count: Int) -> String {
    String(AttributedString(localized: "^[\(count) task](inflect: true)").characters)
}

/// A 0...1 ratio as a whole percentage in the user's locale ("42%").
public func formatPercent(_ ratio: Double) -> String {
    ratio.formatted(.percent.precision(.fractionLength(0)))
}

public func formatDuration(seconds: Int) -> String {
    let hours = seconds / 3600
    let minutes = (seconds % 3600) / 60
    let remaining = seconds % 60
    if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, remaining) }
    return String(format: "%02d:%02d", minutes, remaining)
}

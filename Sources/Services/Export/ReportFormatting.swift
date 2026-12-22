import Foundation

/// Text formatting for exported files.
///
/// An export is a document, not a screen: the same data must produce the same
/// bytes on every Mac, whatever language or region the user runs in. So every
/// date rendered into a workbook or file name goes through these styles, which
/// pin the locale to `en_US_POSIX` and the calendar to Gregorian — only the
/// time zone is taken from the data, because that is where the work happened.
///
/// The styles are value types (`Sendable`), built once per export rather than
/// once per call, unlike the `DateFormatter`s they replace.
public struct ReportFormatting: Sendable {
    /// The locale every export uses, regardless of the user's settings.
    public static let locale = Locale(identifier: "en_US_POSIX")

    /// "March 2026" — the period band above the Gantt columns.
    public let monthYear: Date.VerbatimFormatStyle
    /// "2 Mar 2026" — sheet subtitles.
    public let dayMonthYear: Date.VerbatimFormatStyle
    /// "2026-03-06" — file name stamps.
    public let isoDay: Date.VerbatimFormatStyle

    public init(timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Self.locale
        calendar.timeZone = timeZone
        monthYear = Date.VerbatimFormatStyle(
            format: "\(month: .wide) \(year: .defaultDigits)",
            locale: Self.locale, timeZone: timeZone, calendar: calendar
        )
        dayMonthYear = Date.VerbatimFormatStyle(
            format: "\(day: .defaultDigits) \(month: .abbreviated) \(year: .defaultDigits)",
            locale: Self.locale, timeZone: timeZone, calendar: calendar
        )
        isoDay = Date.VerbatimFormatStyle(
            format: "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits)",
            locale: Self.locale, timeZone: timeZone, calendar: calendar
        )
    }

    /// Formatting for data recorded in `calendar`'s time zone.
    public init(for calendar: Calendar) {
        self.init(timeZone: calendar.timeZone)
    }
}

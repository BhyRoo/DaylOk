import Foundation

/// What Kynora remembers about one event occurrence: its times and whether a
/// change is waiting in the bell. Never the title — that stays in the calendar.
public struct SeenEvent: Identifiable, Hashable, Sendable {
    public enum Change: String, Hashable, Sendable {
        case added, moved, cancelled
    }

    public var id: String
    public var seriesID: String
    public var calendarID: String
    public var start: Date
    public var end: Date
    /// Waiting in the bell; `nil` = nothing to report.
    public var change: Change?
    public var previousStart: Date?
    public var changedAt: Date?

    public init(
        id: String, seriesID: String, calendarID: String, start: Date, end: Date,
        change: Change? = nil, previousStart: Date? = nil, changedAt: Date? = nil
    ) {
        self.id = id
        self.seriesID = seriesID
        self.calendarID = calendarID
        self.start = start
        self.end = end
        self.change = change
        self.previousStart = previousStart
        self.changedAt = changedAt
    }

    init(_ event: CalendarEvent) {
        self.init(id: event.id, seriesID: event.seriesID, calendarID: event.calendarID, start: event.start, end: event.end)
    }
}

/// A calendar Kynora has seen. `addedAt` is set while "new calendar" waits in
/// the bell.
public struct KnownCalendar: Identifiable, Hashable, Sendable {
    public var id: String
    public var addedAt: Date?

    public init(id: String, addedAt: Date? = nil) {
        self.id = id
        self.addedAt = addedAt
    }
}

/// One line under "Incoming events" in the bell.
public struct IncomingEvent: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case added
        case moved(from: Date?)
        case cancelled
        /// A whole calendar at once, instead of one line per event.
        case newCalendar(eventCount: Int)
    }

    public var kind: Kind
    public var event: CalendarEvent?
    public var seriesID: String
    public var calendar: CalendarInfo?
    public var start: Date
    public var hasConflict: Bool
    public var changedAt: Date

    public init(
        kind: Kind, event: CalendarEvent? = nil, seriesID: String, calendar: CalendarInfo? = nil,
        start: Date, hasConflict: Bool = false, changedAt: Date
    ) {
        self.kind = kind
        self.event = event
        self.seriesID = seriesID
        self.calendar = calendar
        self.start = start
        self.hasConflict = hasConflict
        self.changedAt = changedAt
    }

    /// A later change to the same meeting counts as new again.
    public var id: String { "calendar-\(seriesID)-\(Int(changedAt.timeIntervalSince1970))" }
}

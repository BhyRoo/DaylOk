import Foundation

/// One occurrence of an event from the user's calendars (Calendar.app,
/// iCloud, Google, Exchange… whatever macOS is signed in to).
///
/// Read-only and never stored: Kynora shows events next to tasks and can turn
/// one into a task, but the calendar stays the source of truth for meetings.
public struct CalendarEvent: Identifiable, Hashable, Sendable {
    /// How the user has answered an invitation.
    public enum Participation: String, Hashable, Sendable {
        /// Not an invitation (the user's own event, or no attendees).
        case none
        case pending
        case accepted
        case tentative
        case declined

        public var title: String {
            switch self {
            case .none: String(localized: "Event")
            case .pending: String(localized: "Invitation · not answered")
            case .accepted: String(localized: "Accepted")
            case .tentative: String(localized: "Maybe")
            case .declined: String(localized: "Declined")
            }
        }
    }

    /// Stable per *occurrence*: a repeating meeting has one id per date, so
    /// adding Tuesday's standup as a task does not mark Wednesday's as added.
    public var id: String
    /// The repeating meeting this belongs to; its own id for a single event.
    public var seriesID: String
    public var calendarID: String
    public var calendarTitle: String
    public var calendarColorHex: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var location: String?
    public var notes: String?
    public var url: URL?
    public var organizer: String?
    public var participation: Participation

    public init(
        id: String,
        seriesID: String? = nil,
        calendarID: String,
        calendarTitle: String,
        calendarColorHex: String = "#0A84FF",
        title: String,
        start: Date,
        end: Date,
        isAllDay: Bool = false,
        location: String? = nil,
        notes: String? = nil,
        url: URL? = nil,
        organizer: String? = nil,
        participation: Participation = .none
    ) {
        self.id = id
        self.seriesID = seriesID ?? id
        self.calendarID = calendarID
        self.calendarTitle = calendarTitle
        self.calendarColorHex = calendarColorHex
        self.title = title
        self.start = start
        self.end = max(end, start)
        self.isAllDay = isAllDay
        self.location = location
        self.notes = notes
        self.url = url
        self.organizer = organizer
        self.participation = participation
    }

    /// An invitation the user has not said yes or no to.
    public var needsResponse: Bool { participation == .pending || participation == .tentative }

    /// Declined meetings take no time, so they never cause a conflict.
    public var blocksTime: Bool { !isAllDay && participation != .declined }

    public var durationMinutes: Int { max(0, Int(end.timeIntervalSince(start) / 60)) }
}

/// A calendar the user can show or hide.
public struct CalendarInfo: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var colorHex: String
    /// The account it belongs to, e.g. "iCloud" or a Google address.
    public var sourceTitle: String

    public init(id: String, title: String, colorHex: String, sourceTitle: String) {
        self.id = id
        self.title = title
        self.colorHex = colorHex
        self.sourceTitle = sourceTitle
    }
}

/// Whether Kynora may read the user's calendars.
public enum CalendarAccess: String, Hashable, Sendable {
    case notDetermined
    case granted
    case denied
    /// Blocked by a device-management profile; the user cannot change it.
    case restricted
}

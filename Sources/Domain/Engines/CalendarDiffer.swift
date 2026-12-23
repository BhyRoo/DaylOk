import Foundation

/// Finds what changed in the user's calendars since the last look.
///
/// The first look only remembers what is there. After that an event that
/// appears, moves or disappears within the next two weeks is reported — once
/// per series. Events further away are remembered silently, so a meeting from
/// a year ago does not look new when its date comes near.
public struct CalendarDiffer: Sendable {
    /// Only changes this close are worth reporting.
    public static let reportDays = 14
    /// How far ahead events are remembered.
    public static let rememberDays = 120

    public struct Result: Equatable, Sendable {
        public var events: [SeenEvent]
        public var calendars: [KnownCalendar]
    }

    private let calendar: Calendar

    public init(calendar: Calendar) { self.calendar = calendar }

    /// - Parameters:
    ///   - current: every event from now through `rememberDays`, hidden calendars included.
    ///   - hidden: calendars the user does not want to see; never reported.
    public func diff(
        seen: [SeenEvent], known: [KnownCalendar],
        current: [CalendarEvent], calendars: [CalendarInfo], hidden: Set<String>, now: Date
    ) -> Result {
        let isFirstLook = known.isEmpty
        let knownIDs = Set(known.map(\.id))
        let calendarIDs = Set(calendars.map(\.id))
        let today = calendar.epochDay(for: now)
        let reportEnd = calendar.date(from: today.adding(days: Self.reportDays + 1))

        func isReported(_ calendarID: String, _ start: Date, _ end: Date) -> Bool {
            !isFirstLook && knownIDs.contains(calendarID) && !hidden.contains(calendarID) && end > now && start < reportEnd
        }

        let seenByID = Dictionary(seen.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let current = Dictionary(current.filter { $0.end > now }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Upcoming occurrences that are gone, by series.
        let missing = Dictionary(
            grouping: seen.filter {
                $0.end > now && current[$0.id] == nil && calendarIDs.contains($0.calendarID)
            },
            by: \.seriesID
        )
        let seenSeries = Set(seen.map(\.seriesID))
        let currentSeries = Set(current.values.map(\.seriesID))

        var result: [SeenEvent] = []
        var reportedSeries = Set<String>()
        for event in current.values.sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) {
            var row = seenByID[event.id] ?? SeenEvent(event)
            row.calendarID = event.calendarID
            let mayReport = isReported(event.calendarID, event.start, event.end) && event.participation != .declined

            if let old = seenByID[event.id] {
                if old.change == .cancelled { row.change = nil }
                if old.start != event.start || old.end != event.end {
                    row.start = event.start
                    row.end = event.end
                    let original = old.change == .moved ? old.previousStart ?? old.start : old.start
                    if old.change == .added {
                        row.changedAt = now
                    } else if original == event.start, old.start != event.start {
                        // Moved back to where it was.
                        row.change = nil
                    } else if mayReport, reportedSeries.insert(event.seriesID).inserted {
                        row.change = .moved
                        row.previousStart = original
                        row.changedAt = now
                    }
                }
            } else if mayReport, !reportedSeries.contains(event.seriesID) {
                if let gone = missing[event.seriesID]?.min(by: { $0.start < $1.start }) {
                    // A repeating meeting whose dates changed gets new ids.
                    row.change = .moved
                    row.previousStart = gone.start
                    row.changedAt = now
                    reportedSeries.insert(event.seriesID)
                } else if !seenSeries.contains(event.seriesID) {
                    row.change = .added
                    row.changedAt = now
                    reportedSeries.insert(event.seriesID)
                }
            }
            if row.change == nil {
                row.previousStart = nil
                row.changedAt = nil
            }
            result.append(row)
        }

        for (series, rows) in missing {
            let waiting = rows.first { $0.change == .cancelled }
            if let waiting {
                result.append(waiting)
            } else if !reportedSeries.contains(series), !currentSeries.contains(series) || rows.count == 1,
                      // Never seen by the user before it vanished: nothing to tell.
                      !rows.contains(where: { $0.change == .added }),
                      var first = rows.filter({ isReported($0.calendarID, $0.start, $0.end) }).min(by: { $0.start < $1.start }) {
                first.change = .cancelled
                first.previousStart = nil
                first.changedAt = now
                result.append(first)
            }
        }

        let calendarRows = calendars.map { info in
            known.first { $0.id == info.id }
                ?? KnownCalendar(id: info.id, addedAt: isFirstLook || hidden.contains(info.id) ? nil : now)
        }
        return Result(events: result.sorted { $0.id < $1.id }, calendars: calendarRows)
    }
}

/// Finds the video-call link of a meeting. Only links to known meeting
/// services count: an invitation's text comes from other people.
public enum MeetingLink {
    private static let hosts = [
        "zoom.us", "zoomgov.com", "meet.google.com", "teams.microsoft.com", "teams.live.com",
        "webex.com", "whereby.com", "meet.jit.si", "facetime.apple.com", "gotomeeting.com", "bluejeans.com",
    ]

    public static func find(in event: CalendarEvent) -> URL? {
        if let url = event.url, isMeeting(url) { return url }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in [event.location, event.notes].compactMap({ $0 }) {
            let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            if let url = matches.compactMap(\.url).first(where: isMeeting) { return url }
        }
        return nil
    }

    public static func isMeeting(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

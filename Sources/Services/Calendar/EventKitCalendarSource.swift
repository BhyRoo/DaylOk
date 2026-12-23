import Foundation
import EventKit
import CoreGraphics
import Domain

/// Reads the user's calendars through EventKit — every account macOS is
/// signed in to (iCloud, Google, Exchange, CalDAV…), invitations included.
///
/// Kynora only reads. Accepting or declining an invitation stays in
/// Calendar.app, which is where the organiser expects the answer to come from.
public actor EventKitCalendarSource: CalendarEventSource {
    private let store = EKEventStore()

    public init() {}

    /// EventKit refuses — and macOS terminates the app — if the bundle has no
    /// usage description, which is the case when running unbundled from
    /// `swift run`. Treat that as "restricted" instead of asking.
    private nonisolated var canAsk: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") != nil
    }

    public func access() async -> CalendarAccess {
        guard canAsk else { return .restricted }
        return Self.map(EKEventStore.authorizationStatus(for: .event))
    }

    public func requestAccess() async throws -> CalendarAccess {
        guard canAsk else { return .restricted }
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            _ = try await store.requestFullAccessToEvents()
        }
        return Self.map(EKEventStore.authorizationStatus(for: .event))
    }

    public func calendars() async -> [CalendarInfo] {
        guard await access() == .granted else { return [] }
        return store.calendars(for: .event)
            .map { calendar in
                CalendarInfo(
                    id: calendar.calendarIdentifier,
                    title: calendar.title,
                    colorHex: Self.hex(calendar.cgColor),
                    sourceTitle: calendar.source?.title ?? ""
                )
            }
            .sorted { ($0.sourceTitle, $0.title) < ($1.sourceTitle, $1.title) }
    }

    public func events(from start: Date, to end: Date) async throws -> [CalendarEvent] {
        guard await access() == .granted, start < end else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).map(Self.map)
    }

    public nonisolated func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let observer = NotificationCenter.default.addObserver(
                forName: .EKEventStoreChanged, object: nil, queue: nil
            ) { _ in continuation.yield() }
            let token = ObserverToken(observer)
            continuation.onTermination = { _ in NotificationCenter.default.removeObserver(token.observer) }
        }
    }

    // MARK: - Mapping

    private static func map(_ status: EKAuthorizationStatus) -> CalendarAccess {
        switch status {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        // Write-only access cannot read events, so for Kynora it is a no.
        case .denied, .writeOnly: .denied
        @unknown default: .denied
        }
    }

    private static func map(_ event: EKEvent) -> CalendarEvent {
        CalendarEvent(
            id: occurrenceID(event),
            seriesID: event.calendarItemExternalIdentifier ?? event.calendarItemIdentifier,
            calendarID: event.calendar?.calendarIdentifier ?? "",
            calendarTitle: event.calendar?.title ?? "",
            calendarColorHex: event.calendar.map { hex($0.cgColor) } ?? "#0A84FF",
            title: (event.title?.isEmpty == false ? event.title : nil) ?? String(localized: "Untitled event"),
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            location: event.location?.isEmpty == false ? event.location : nil,
            notes: event.notes?.isEmpty == false ? event.notes : nil,
            url: event.url,
            organizer: event.organizer?.name,
            participation: participation(event)
        )
    }

    /// One id per occurrence: a repeating meeting is keyed by its original
    /// occurrence date (which survives moving that one occurrence); a single
    /// event by its identifier alone (which survives moving the event).
    private static func occurrenceID(_ event: EKEvent) -> String {
        let base = event.calendarItemExternalIdentifier ?? event.calendarItemIdentifier
        guard event.hasRecurrenceRules, let occurrence = event.occurrenceDate else { return base }
        return "\(base)@\(Int(occurrence.timeIntervalSince1970))"
    }

    private static func participation(_ event: EKEvent) -> CalendarEvent.Participation {
        guard let attendees = event.attendees, !attendees.isEmpty,
              let me = attendees.first(where: \.isCurrentUser)
        else { return .none }
        if event.organizer?.isCurrentUser == true { return .none }
        return switch me.participantStatus {
        case .accepted, .completed, .delegated, .inProcess: .accepted
        case .declined: .declined
        case .tentative: .tentative
        case .pending, .unknown: .pending
        @unknown default: .pending
        }
    }

    private static func hex(_ color: CGColor?) -> String {
        guard let color,
              let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = color.converted(to: srgb, intent: .defaultIntent, options: nil),
              let components = converted.components, components.count >= 3
        else { return "#0A84FF" }
        let channel = { (value: CGFloat) in Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", channel(components[0]), channel(components[1]), channel(components[2]))
    }
}

/// Lets the notification observer cross into the termination handler.
private final class ObserverToken: @unchecked Sendable {
    let observer: NSObjectProtocol
    init(_ observer: NSObjectProtocol) { self.observer = observer }
}

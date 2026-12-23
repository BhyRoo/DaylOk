import Foundation
import Domain

public struct CalendarInboxStore: CalendarInboxRepository {
    private let database: SQLiteDatabase

    init(database: SQLiteDatabase) { self.database = database }

    public func events() async throws -> [SeenEvent] { try await Self.fetch(database, "ORDER BY start_at, id") }

    public func calendars() async throws -> [KnownCalendar] {
        try await database.query("SELECT id, added_at FROM calendars_known ORDER BY id;")
            .compactMap { row in row.string("id").map { KnownCalendar(id: $0, addedAt: row.date("added_at")) } }
    }

    public func replace(events: [SeenEvent], calendars: [KnownCalendar]) async throws {
        var statements = [
            Statement("DELETE FROM calendar_events_seen;", []),
            Statement("DELETE FROM calendars_known;", []),
        ]
        statements += try events.map(Self.upsertStatement)
        statements += calendars.map {
            Statement("INSERT INTO calendars_known (id, added_at) VALUES (?,?);", [.text($0.id), .date($0.addedAt)])
        }
        try await database.executeBatch(statements)
    }
}

extension CalendarInboxStore: TableMapping {
    static let table = "calendar_events_seen"
    static let columns = ["id", "series_id", "calendar_id", "start_at", "end_at", "change", "previous_start_at", "changed_at"]
    static let updatedColumns = Array(columns.dropFirst())

    static func values(_ event: SeenEvent) -> [SQLValue] {
        [
            .text(event.id), .text(event.seriesID), .text(event.calendarID), .date(event.start), .date(event.end),
            .text(event.change?.rawValue), .date(event.previousStart), .date(event.changedAt),
        ]
    }

    static func decode(_ row: Row) throws -> SeenEvent {
        SeenEvent(
            id: row.string("id") ?? "",
            seriesID: row.string("series_id") ?? "",
            calendarID: row.string("calendar_id") ?? "",
            start: row.date("start_at") ?? .distantPast,
            end: row.date("end_at") ?? .distantPast,
            change: row.string("change").flatMap(SeenEvent.Change.init(rawValue:)),
            previousStart: row.date("previous_start_at"),
            changedAt: row.date("changed_at")
        )
    }
}

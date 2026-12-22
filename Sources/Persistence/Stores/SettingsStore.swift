import Foundation
import Domain

/// Settings live in a key/value table holding one JSON document, so adding a
/// preference never needs a migration.
public struct SettingsStore: SettingsRepository {
    private static let key = "app_settings"
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func load() async throws -> AppSettings {
        let rows = try await database.query(
            "SELECT value FROM settings WHERE key = ?;",
            [.text(Self.key)]
        )
        guard let json = rows.first?.string("value"),
              let settings = JSONCoding.decode(AppSettings.self, from: json)
        else { return .default }
        return settings
    }

    public func save(_ settings: AppSettings) async throws {
        try await database.executeBatch([try Self.upsert(settings)])
    }

    static func upsert(_ settings: AppSettings) throws -> Statement {
        Statement(
            """
            INSERT INTO settings (key, value) VALUES (?,?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value;
            """,
            [.text(key), .text(try JSONCoding.encode(settings))]
        )
    }
}

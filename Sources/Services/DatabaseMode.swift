import Foundation
import Persistence

/// Which SQLite file Kynora currently points at: the user's real data, or a
/// disposable, fully separate example database seeded with sample data.
///
/// Earlier, "sample data" meant inserting demo rows alongside the user's own
/// in the *same* database and tracking them for later removal. That worked,
/// but it meant real and example data always shared one file — this instead
/// keeps them as two entirely separate `.sqlite` files, so looking at sample
/// data can never touch, duplicate into, or risk corrupting real records.
///
/// The choice is a tiny marker file next to the databases themselves — not a
/// row inside either one, since the app has to know which file to open
/// *before* any database exists to open. Switching takes effect on next
/// launch, exactly like restoring a backup already does.
public enum DatabaseMode: String, Sendable, Equatable {
    case real
    case example

    private static var markerURL: URL {
        DatabaseStack.defaultURL()
            .deletingLastPathComponent()
            .appendingPathComponent("active-database.txt")
    }

    public static var exampleDatabaseURL: URL {
        DatabaseStack.defaultURL()
            .deletingLastPathComponent()
            .appendingPathComponent("example.sqlite")
    }

    /// The mode the app will open into on next launch (and the one it
    /// opened into this launch, since nothing changes it mid-session).
    public static var current: DatabaseMode {
        guard let raw = try? String(contentsOf: markerURL, encoding: .utf8) else { return .real }
        return DatabaseMode(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .real
    }

    /// Records the choice for next launch. Does not touch either database —
    /// switching *to* `.example` only creates/seeds that file the next time
    /// `AppEnvironment.live()` actually opens it.
    public func activate() throws {
        try FileManager.default.createDirectory(
            at: Self.markerURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try rawValue.write(to: Self.markerURL, atomically: true, encoding: .utf8)
    }

    public var databaseURL: URL {
        switch self {
        case .real: DatabaseStack.defaultURL()
        case .example: Self.exampleDatabaseURL
        }
    }
}

import Foundation
import os

/// Carries data over from the app's previous name.
///
/// The app was called DaylOk and kept everything under
/// `Application Support/DaylOk/daylok.sqlite` (plus `-wal`/`-shm`, the
/// attachment folders and the database-mode marker). As Kynora it lives under
/// `Application Support/Kynora/kynora.sqlite`. Run once at launch, before any
/// database is opened: if the old folder exists and the new one does not, the
/// whole folder is moved and the database files are renamed. Never overwrites
/// anything, and does nothing at all once the new folder exists.
public enum LegacyDataMigration {
    private static let logger = Logger(subsystem: "com.kynora.app", category: "migration")

    static let legacyFolder = "DaylOk"
    static let legacyDatabaseName = "daylok.sqlite"

    public enum Outcome: Equatable, Sendable {
        case nothingToMigrate
        case alreadyMigrated
        case migrated
    }

    /// Migrates inside the user's Application Support directory.
    @discardableResult
    public static func migrateIfNeeded() -> Outcome {
        let current = DatabaseStack.defaultURL()
        let base = current.deletingLastPathComponent().deletingLastPathComponent()
        do {
            return try migrate(
                in: base,
                to: current.deletingLastPathComponent().lastPathComponent,
                databaseName: current.lastPathComponent
            )
        } catch {
            // Leave the old data exactly where it was: a later launch can try
            // again, and nothing has been half-moved into the new location.
            logger.error("Could not move data from \(legacyFolder, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .nothingToMigrate
        }
    }

    /// Testable core: `base` stands in for Application Support.
    static func migrate(in base: URL, to folder: String, databaseName: String) throws -> Outcome {
        let fileManager = FileManager.default
        let legacy = base.appendingPathComponent(legacyFolder, isDirectory: true)
        let target = base.appendingPathComponent(folder, isDirectory: true)

        guard fileManager.fileExists(atPath: legacy.path) else { return .nothingToMigrate }
        guard !fileManager.fileExists(atPath: target.path) else { return .alreadyMigrated }

        // Rename the database files inside a staging copy of the folder, then
        // move the finished folder into place in one step, so the new location
        // only ever appears complete.
        let staging = base.appendingPathComponent(".\(folder)-migrating-\(UUID().uuidString)", isDirectory: true)
        try fileManager.copyItem(at: legacy, to: staging)
        do {
            for suffix in ["", "-wal", "-shm"] {
                let old = staging.appendingPathComponent(legacyDatabaseName + suffix)
                guard fileManager.fileExists(atPath: old.path) else { continue }
                try fileManager.moveItem(at: old, to: staging.appendingPathComponent(databaseName + suffix))
            }
            try fileManager.moveItem(at: staging, to: target)
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
        // The copy is complete and in place; only now retire the old folder.
        try? fileManager.removeItem(at: legacy)
        logger.info("Moved data from \(legacyFolder, privacy: .public) to \(folder, privacy: .public)")
        return .migrated
    }
}

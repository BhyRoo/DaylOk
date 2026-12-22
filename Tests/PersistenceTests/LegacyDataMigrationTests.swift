import Foundation
import Testing
@testable import Persistence

@Suite("Moving data from the DaylOk folder")
struct LegacyDataMigrationTests {
    private func makeBase() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kynora-legacy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) throws -> String {
        String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    @Test("The old folder moves over, database files renamed, everything else intact")
    func migratesEverything() throws {
        let base = try makeBase()
        let legacy = base.appendingPathComponent("DaylOk")
        try write("db", to: legacy.appendingPathComponent("daylok.sqlite"))
        try write("wal", to: legacy.appendingPathComponent("daylok.sqlite-wal"))
        try write("example", to: legacy.appendingPathComponent("example.sqlite"))
        try write("example", to: legacy.appendingPathComponent("active-database.txt"))
        try write("png", to: legacy.appendingPathComponent("Attachments/T1/shot.png"))

        let outcome = try LegacyDataMigration.migrate(in: base, to: "Kynora", databaseName: "kynora.sqlite")

        let target = base.appendingPathComponent("Kynora")
        #expect(outcome == .migrated)
        #expect(try read(target.appendingPathComponent("kynora.sqlite")) == "db")
        #expect(try read(target.appendingPathComponent("kynora.sqlite-wal")) == "wal")
        #expect(try read(target.appendingPathComponent("example.sqlite")) == "example")
        #expect(try read(target.appendingPathComponent("active-database.txt")) == "example")
        #expect(try read(target.appendingPathComponent("Attachments/T1/shot.png")) == "png")
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(!FileManager.default.fileExists(atPath: target.appendingPathComponent("daylok.sqlite").path))
    }

    @Test("An existing Kynora folder is never overwritten")
    func neverOverwrites() throws {
        let base = try makeBase()
        try write("old", to: base.appendingPathComponent("DaylOk/daylok.sqlite"))
        try write("new", to: base.appendingPathComponent("Kynora/kynora.sqlite"))

        let outcome = try LegacyDataMigration.migrate(in: base, to: "Kynora", databaseName: "kynora.sqlite")

        #expect(outcome == .alreadyMigrated)
        #expect(try read(base.appendingPathComponent("Kynora/kynora.sqlite")) == "new")
        #expect(try read(base.appendingPathComponent("DaylOk/daylok.sqlite")) == "old")
    }

    @Test("A fresh install has nothing to move")
    func freshInstall() throws {
        let base = try makeBase()
        let outcome = try LegacyDataMigration.migrate(in: base, to: "Kynora", databaseName: "kynora.sqlite")
        #expect(outcome == .nothingToMigrate)
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("Kynora").path))
    }
}

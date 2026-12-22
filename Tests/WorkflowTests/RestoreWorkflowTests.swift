import Foundation
import Testing
@testable import Domain
@testable import Services

@Suite("Restore and import without relaunch")
struct RestoreWorkflowTests {
    private func temporaryFile(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("kynora-restore-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name)
    }

    @Test("Restoring a backup makes its tasks and settings live in the running app")
    func restoreIsLive() async throws {
        // The backup: one task and a non-default workday.
        let source = try await AppEnvironment.inMemory()
        var settings = source.settings
        settings.workdayStartMinutes = 7 * 60
        try await source.updateSettings(settings)
        let saved = try await source.tasks.quickCapture("Task from the backup")
        let url = temporaryFile("backup.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await source.backup.backup(to: url)

        // A different running app restores it.
        let running = try await AppEnvironment.inMemory()
        _ = try await running.tasks.quickCapture("Task that disappears")
        #expect(running.settings.workdayStartMinutes != 7 * 60)

        try await running.restoreBackup(from: url)

        #expect(running.settings.workdayStartMinutes == 7 * 60)
        let restored = try await running.queries.task(id: saved.id)
        #expect(restored?.title == "Task from the backup")
    }

    @Test("Importing an archive applies its settings immediately")
    func importIsLive() async throws {
        let source = try await AppEnvironment.inMemory()
        var settings = source.settings
        settings.defaultEstimateMinutes = 45
        try await source.updateSettings(settings)
        let archive = try await source.backup.exportArchive()

        let running = try await AppEnvironment.inMemory()
        try await running.importArchive(archive)

        #expect(running.settings.defaultEstimateMinutes == 45)
    }
}

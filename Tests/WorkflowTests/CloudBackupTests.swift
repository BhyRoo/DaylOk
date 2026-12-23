import Foundation
import Testing
@testable import Domain
@testable import Persistence
@testable import Services

@Suite("Cloud copy")
struct CloudBackupTests {
    /// One app with a local backup folder and a stand-in for a cloud folder.
    private struct Setup {
        let environment: AppEnvironment
        let clock: MutableClock
        let notifications: RecordingNotificationService
        let root: URL
        let cloud: URL

        var copies: URL { cloud.appendingPathComponent(CloudBackupService.folderName) }

        /// Everything in the copies folder, hidden files included.
        func names() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: copies.path)) ?? []).sorted()
        }

        func copy(_ index: Int = 0) throws -> URL {
            let names = names()
            try #require(names.indices.contains(index))
            return copies.appendingPathComponent(names[index])
        }

        func change(_ edit: (inout CloudBackupPreferences) -> Void) async throws {
            var settings = environment.settings
            edit(&settings.cloudBackup)
            try await environment.updateSettings(settings)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    private func makeSetup(
        at date: String = "2026-03-02 18:00", _ edit: (inout CloudBackupPreferences) -> Void = { _ in }
    ) async throws -> Setup {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kynora-cloud-test-\(UUID().uuidString)", isDirectory: true)
        let local = root.appendingPathComponent("Local", isDirectory: true), cloud = root.appendingPathComponent("Cloud", isDirectory: true)
        for folder in [local, cloud] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        var settings = AppSettings.default
        // Always set: without it backups would go to the user's real folder.
        settings.backup.folderPath = local.path
        settings.backup.isEnabled = true
        settings.cloudBackup.isEnabled = true
        settings.cloudBackup.folderPath = cloud.path
        edit(&settings.cloudBackup)
        let clock = MutableClock(now: TestSupport.date(date), calendar: TestSupport.calendar)
        let notifications = RecordingNotificationService()
        let environment = try await AppEnvironment.inMemory(timeSource: clock, settings: settings, notifications: notifications)
        return Setup(environment: environment, clock: clock, notifications: notifications, root: root, cloud: cloud)
    }

    private func makeTarget(like setup: Setup) async throws -> AppEnvironment {
        try await AppEnvironment.inMemory(timeSource: setup.clock)
    }

    private func archive(in package: URL) throws -> BackupService.Archive {
        try BackupService.decodeArchive(try Data(contentsOf: package.appendingPathComponent(BackupPackage.archiveName)))
    }

    private func finishedTask(_ title: String, in environment: AppEnvironment) async throws -> WorkTask {
        let task = try await environment.tasks.quickCapture(title)
        _ = try await environment.tasks.start(task.id)
        return try await environment.tasks.complete(task.id)
    }

    // MARK: - Preferences

    @Test("Off by default; missing keys are defaults and null means forever")
    func preferences() throws {
        #expect(!AppSettings.default.cloudBackup.isEnabled)
        func decode(_ json: String) throws -> CloudBackupPreferences {
            try JSONDecoder().decode(CloudBackupPreferences.self, from: Data(json.utf8))
        }
        let empty = try decode("{}")
        #expect(empty == CloudBackupPreferences())
        #expect(empty.retentionDays == 30)
        #expect(empty.parts == nil && !empty.isPartial && empty.includes(.notes))
        #expect(try decode(#"{"retentionDays":null}"#).retentionDays == nil)

        let chosen = try decode(#"{"parts":["notes","from the future"]}"#)
        #expect(chosen.parts == [.notes] && chosen.isPartial)
        #expect(chosen.includes(.notes) && !chosen.includes(.plans))

        var settings = AppSettings.default
        settings.cloudBackup.isEnabled = true
        settings.cloudBackup.parts = []
        settings.cloudBackup.months = 6
        settings.cloudBackup.retentionDays = nil
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)).cloudBackup == settings.cloudBackup)
    }

    // MARK: - Schedule

    @Test("Follows each local backup, and nothing else")
    func withLocal() async throws {
        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        #expect(await setup.environment.cloudBackup.runIfDue(afterLocalBackup: false) == .notDue)
        #expect(setup.names().isEmpty)

        #expect(await setup.environment.runAutomaticBackupIfDue())
        #expect(setup.names().count == 1)
        #expect(await !setup.environment.runAutomaticBackupIfDue())
        #expect(setup.names().count == 1)

        setup.clock.advance(minutes: 5)
        try await setup.environment.backUpNow()
        #expect(setup.names().count == 2)
        // Finished copies only, nothing half-written.
        #expect(setup.names().allSatisfy { $0.hasPrefix("Kynora ") && $0.hasSuffix(".kynorabackup") })
        #expect(await setup.environment.cloudBackup.status().count == 2)

        try await setup.change { $0.isEnabled = false }
        setup.clock.advance(minutes: 5)
        try await setup.environment.backUpNow()
        #expect(setup.names().count == 2)
    }

    @Test("Weekly copies come when due, manual ones only when asked")
    func weeklyAndManual() async throws {
        let setup = try await makeSetup { $0.schedule = .weekly }
        defer { setup.cleanUp() }
        let cloud = setup.environment.cloudBackup
        #expect(await cloud.runIfDue(afterLocalBackup: false) == .succeeded)
        #expect(await cloud.runIfDue(afterLocalBackup: true) == .notDue)
        setup.clock.advance(minutes: 6 * 24 * 60)
        #expect(await cloud.runIfDue(afterLocalBackup: false) == .notDue)
        setup.clock.advance(minutes: 24 * 60)
        #expect(await cloud.runIfDue(afterLocalBackup: false) == .succeeded)

        try await setup.change { $0.schedule = .manual }
        setup.clock.advance(minutes: 30 * 24 * 60)
        #expect(await cloud.runIfDue(afterLocalBackup: true) == .notDue)
        #expect(await cloud.runIfDue(afterLocalBackup: false) == .notDue)
        #expect(setup.names().count == 2)
        try await cloud.copyNow()
        #expect(setup.names().count == 3)
    }

    // MARK: - What is in it

    @Test("A complete copy brings everything back, attachment files too")
    func completeCopy() async throws {
        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        // The local backup leaves files out; a complete cloud copy never does.
        var settings = setup.environment.settings
        settings.backup.includesAttachments = false
        settings.workdayStartMinutes = 7 * 60
        try await setup.environment.updateSettings(settings)
        let task = try await setup.environment.tasks.quickCapture("Task with a file")
        try await setup.environment.tasks.addProgressNote(task.id, body: "Half way")
        let file = try await setup.environment.attachments.addData(taskID: task.id, data: Data("hello".utf8), displayName: "a.txt", kind: .file)
        try await setup.environment.cloudBackup.copyNow()

        let target = try await makeTarget(like: setup)
        let replaced = try await target.tasks.quickCapture("Replaced")
        try await target.restoreBackup(from: try setup.copy())
        #expect(try await target.queries.task(id: task.id)?.title == "Task with a file")
        #expect(try await target.queries.task(id: replaced.id) == nil)
        #expect(try await target.tasks.notes(for: task.id).map(\.body) == ["Half way"])
        #expect(try Data(contentsOf: target.attachments.url(for: file)) == Data("hello".utf8))
        #expect(target.settings.workdayStartMinutes == 7 * 60)
    }

    @Test("A partial copy holds only the chosen parts, and is added on restore")
    func chosenParts() async throws {
        let setup = try await makeSetup { $0.parts = [.notes] }
        defer { setup.cleanUp() }
        let source = setup.environment
        let task = try await source.tasks.quickCapture("Chosen")
        try await source.tasks.addProgressNote(task.id, body: "Kept note")
        _ = try await source.attachments.addData(taskID: task.id, data: Data("x".utf8), displayName: "a.txt", kind: .file)
        _ = try await source.planning.setWorkingHours(WorkingHours(startMinutes: 420, endMinutes: 900), for: source.timeSource.today)
        try await source.habits.save(Habit(title: "Read", startDay: source.timeSource.today))
        try await source.cloudBackup.copyNow()

        let package = try setup.copy()
        #expect(try FileManager.default.contentsOfDirectory(atPath: package.path).sorted() == ["archive.json", "manifest.json"])
        #expect(BackupPackage.manifest(at: package)?.isPartial == true)
        let archive = try archive(in: package)
        #expect(archive.tasks.map(\.id) == [task.id])
        #expect(archive.notes.map(\.body) == ["Kept note"])
        #expect(archive.plans.isEmpty && archive.habits.isEmpty && archive.reminders.isEmpty)
        #expect(archive.attachments.isEmpty && archive.templates.isEmpty && archive.settings == nil)

        let target = try await makeTarget(like: setup)
        let own = try await target.tasks.quickCapture("Mine")
        var settings = target.settings
        settings.defaultEstimateMinutes = 45
        try await target.updateSettings(settings)
        try await target.restoreBackup(from: package)
        #expect(try await target.queries.task(id: own.id)?.title == "Mine")
        #expect(try await target.queries.task(id: task.id)?.title == "Chosen")
        #expect(target.settings.defaultEstimateMinutes == 45)
    }

    @Test("A limited period leaves out old finished work but never open tasks")
    func limitedPeriod() async throws {
        let setup = try await makeSetup(at: "2026-01-05 10:00") { $0.months = 3 }
        defer { setup.cleanUp() }
        let source = setup.environment
        let oldDone = try await finishedTask("Old and done", in: source)
        let oldFile = try await source.attachments.addData(taskID: oldDone.id, data: Data("old".utf8), displayName: "old.txt", kind: .file)
        let oldOpen = try await source.tasks.quickCapture("Old but open")
        try await source.tasks.addProgressNote(oldOpen.id, body: "January note")
        setup.clock.set("2026-06-01 10:00")
        let recent = try await finishedTask("Recent", in: source)
        let recentFile = try await source.attachments.addData(taskID: recent.id, data: Data("new".utf8), displayName: "new.txt", kind: .file)
        try await source.tasks.addProgressNote(recent.id, body: "June note")
        try await source.cloudBackup.copyNow()

        let archive = try archive(in: try setup.copy())
        #expect(Set(archive.tasks.map(\.id)) == [oldOpen.id, recent.id])
        #expect(archive.notes.map(\.body) == ["June note"])
        #expect(Set(archive.sessions.map(\.taskID)) == [recent.id])
        #expect(archive.events.allSatisfy { $0.taskID != oldDone.id })
        #expect(archive.settings != nil)

        let target = try await makeTarget(like: setup)
        try await target.restoreBackup(from: try setup.copy())
        #expect(try Data(contentsOf: target.attachments.url(for: recentFile)) == Data("new".utf8))
        #expect(!FileManager.default.fileExists(atPath: target.attachments.url(for: oldFile).path))
        #expect(try await target.queries.task(id: oldDone.id) == nil)
    }

    // MARK: - Password

    @Test("An encrypted copy is unreadable, and opens only with its password")
    func encrypted() async throws {
        // Partial, so the title would be plain JSON text without encryption.
        let setup = try await makeSetup { $0.isEncrypted = true; $0.parts = [.attachments] }
        defer { setup.cleanUp() }
        let title = "Zebra negotiation"
        let task = try await setup.environment.tasks.quickCapture(title)
        let file = try await setup.environment.attachments.addData(taskID: task.id, data: Data("secret".utf8), displayName: "a.txt", kind: .file)
        try setup.environment.cloudBackup.setPassword("correct horse")
        try await setup.environment.cloudBackup.copyNow()

        #expect(setup.names().count == 1)
        let copy = try setup.copy()
        #expect(BackupPackage.isEncrypted(copy))
        let bytes = try Data(contentsOf: copy)
        #expect(bytes.range(of: Data(title.utf8)) == nil)
        // Zip entries carry their names in clear text; none may be visible.
        #expect(bytes.range(of: Data(BackupPackage.archiveName.utf8)) == nil)
        #expect(await setup.environment.cloudBackup.status().count == 1)

        let target = try await makeTarget(like: setup)
        let own = try await target.tasks.quickCapture("Mine")
        await #expect(throws: DomainError.self) { try await target.restoreBackup(from: copy, password: "wrong horse") }
        #expect(try await target.queries.task(id: task.id) == nil)
        #expect(try await target.queries.task(id: own.id)?.title == "Mine")

        try await target.restoreBackup(from: copy, password: "correct horse")
        #expect(try await target.queries.task(id: task.id)?.title == title)
        #expect(try await target.queries.task(id: own.id) != nil)
        #expect(try Data(contentsOf: target.attachments.url(for: file)) == Data("secret".utf8))
    }

    @Test("A changed or cut-off encrypted file is refused")
    func damagedFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kynora-cipher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = folder.appendingPathComponent("plain"), sealed = folder.appendingPathComponent("sealed.\(BackupCipher.fileExtension)")
        let damaged = folder.appendingPathComponent("damaged"), opened = folder.appendingPathComponent("opened")
        // More than one piece, so losing exactly the last one is covered.
        let pieceSize = 4 << 20
        let content = Data((0..<(pieceSize + 1000)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try content.write(to: plain)
        let manifest = BackupPackage.Manifest(origin: .manual, createdAt: TestSupport.date("2026-03-02"), includesAttachments: true)
        try BackupCipher.encrypt(plain, to: sealed, password: "pässword", manifest: manifest, rounds: 100_000)
        #expect(BackupCipher.manifest(of: sealed)?.createdAt == manifest.createdAt)

        // The same letters, composed differently.
        try BackupCipher.decrypt(sealed, to: opened, password: "pa\u{308}ssword")
        #expect(try Data(contentsOf: opened) == content)

        let good = try Data(contentsOf: sealed)
        var flipped = good
        flipped[flipped.count - 20] ^= 1
        let lastPiece = 4 + 1000 + 28
        for bad in [flipped, Data(good.dropLast(10)), Data(good.dropLast(lastPiece)), Data(good.prefix(5)), Data("no backup".utf8)] {
            try bad.write(to: damaged)
            #expect(throws: DomainError.self) { try BackupCipher.decrypt(damaged, to: opened, password: "pässword") }
        }
    }

    @Test("Encryption without a password writes nothing")
    func noPassword() async throws {
        let setup = try await makeSetup { $0.isEncrypted = true }
        defer { setup.cleanUp() }
        #expect(!setup.environment.cloudBackup.hasPassword())
        await #expect(throws: DomainError.self) { try await setup.environment.cloudBackup.copyNow() }
        #expect(setup.names().isEmpty)
        #expect(await setup.environment.cloudBackup.status().failure != nil)
    }

    // MARK: - Trouble

    @Test("A missing cloud folder is reported once and leaves the local backup alone")
    func missingFolder() async throws {
        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        try FileManager.default.removeItem(at: setup.cloud)
        func cloudNotices() async -> [String] { await setup.notifications.pendingIdentifiers().filter { $0.hasPrefix("cloud-failed") } }

        try await setup.environment.backUpNow()
        #expect(!FileManager.default.fileExists(atPath: setup.cloud.path))
        let local = await setup.environment.autoBackup.status()
        #expect(local.count == 1 && local.failure == nil)
        let notices = await cloudNotices()
        #expect(notices.count == 1)
        #expect(await setup.environment.cloudBackup.status().failure != nil)

        await setup.notifications.cancel(identifiers: notices)
        setup.clock.advance(minutes: 5)
        try await setup.environment.backUpNow()
        #expect(await cloudNotices().isEmpty)

        try FileManager.default.createDirectory(at: setup.cloud, withIntermediateDirectories: true)
        setup.clock.advance(minutes: 5)
        try await setup.environment.backUpNow()
        #expect(setup.names().count == 1)
        #expect(await setup.environment.cloudBackup.status().failure == nil)
    }

    @Test("The local backup folder cannot be the cloud folder as well")
    func sameFolder() async throws {
        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        try FileManager.default.createDirectory(at: setup.copies, withIntermediateDirectories: true)
        var settings = setup.environment.settings
        settings.backup.folderPath = setup.copies.path
        try await setup.environment.updateSettings(settings)
        await #expect(throws: DomainError.self) { try await setup.environment.cloudBackup.copyNow() }
        await #expect(throws: DomainError.self) { try await setup.environment.cloudBackup.testDestination() }
        #expect(setup.names().isEmpty)
    }

    @Test("Testing the folder leaves nothing behind")
    func testDestination() async throws {
        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        try await setup.environment.cloudBackup.testDestination()
        #expect(setup.names().isEmpty)
        try await setup.change { $0.folderPath = nil }
        await #expect(throws: DomainError.self) { try await setup.environment.cloudBackup.testDestination() }
    }

    // MARK: - Old copies

    @Test("Expiry removes old automatic copies only, and never the newest", arguments: [false, true])
    func expiry(isEncrypted: Bool) async throws {
        let setup = try await makeSetup { $0.retentionDays = 7; $0.isEncrypted = isEncrypted }
        defer { setup.cleanUp() }
        let cloud = setup.environment.cloudBackup
        try cloud.setPassword("correct horse")
        try FileManager.default.createDirectory(at: setup.copies, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: setup.copies.appendingPathComponent("Holiday.txt"))

        #expect(await cloud.runIfDue(afterLocalBackup: true) == .succeeded) // 18:00, automatic
        setup.clock.advance(minutes: 60)
        try await cloud.copyNow() // 19:00, manual
        setup.clock.advance(minutes: 10 * 24 * 60)
        #expect(await cloud.runIfDue(afterLocalBackup: true) == .succeeded)

        let ending = isEncrypted ? BackupCipher.fileExtension : BackupPackage.fileExtension
        #expect(setup.names() == ["Holiday.txt", "Kynora 2026-03-02 19.00.00.\(ending)", "Kynora 2026-03-12 19.00.00.\(ending)"])
        #expect(await cloud.status().count == 2)
    }

    // MARK: - Finding cloud folders

    @Test("Finds the folders of cloud apps")
    func places() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("kynora-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(CloudBackupService.places(home: home).isEmpty)
        for path in [
            "Library/Mobile Documents/com~apple~CloudDocs", "Library/CloudStorage/GoogleDrive-me@example.com/My Drive",
            "Library/CloudStorage/GoogleDrive-me@example.com/Shared drives", "Library/CloudStorage/OneDrive-Example", "Library/CloudStorage/Other",
        ] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let places = CloudBackupService.places(home: home)
        #expect(places.map(\.name) == ["iCloud Drive", "Google Drive · me@example.com", "OneDrive · Example"])
        #expect(places.map(\.url.lastPathComponent) == ["com~apple~CloudDocs", "My Drive", "OneDrive-Example"])
    }
}

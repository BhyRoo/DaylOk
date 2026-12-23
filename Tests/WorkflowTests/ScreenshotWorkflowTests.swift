import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Domain
@testable import Services

/// What the "screen" shows, changed by the test.
private final class FakeScreen: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int? = 1
    /// `nil` = nothing to capture, as when every window is left out.
    var seed: Int? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

@Suite("Periodic screenshots")
struct ScreenshotWorkflowTests {
    private struct Setup {
        var environment: AppEnvironment
        var clock: MutableClock
        var notifications: RecordingNotificationService
        var mail: RecordingMailSender
        var screen: FakeScreen

        func captures() async throws -> [ScreenCapture] {
            let today = environment.timeSource.today.value
            return try await environment.screenshots.captures(in: today...today)
        }

        func startTask(_ title: String = "Write report today") async throws -> WorkTask {
            let task = try await environment.tasks.quickCapture(title)
            return try await environment.tasks.start(task.id)
        }

        func change(_ edit: (inout AppSettings) -> Void) async throws {
            var settings = environment.settings
            edit(&settings)
            try await environment.updateSettings(settings)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: environment.attachments.rootDirectory.deletingLastPathComponent())
        }
    }

    /// Monday 10:00, inside the default working hours, screenshots on.
    private func makeSetup(isHidden: Bool = false, _ edit: (inout AppSettings) -> Void = { _ in }) async throws -> Setup {
        var settings = AppSettings.default
        settings.screenshots.isEnabled = true
        edit(&settings)
        let clock = MutableClock(now: TestSupport.date("2026-03-02 10:00"), calendar: TestSupport.calendar)
        let notifications = RecordingNotificationService(), mail = RecordingMailSender(), screen = FakeScreen()
        let environment = try await AppEnvironment.inMemory(
            timeSource: clock, settings: settings, notifications: notifications,
            grabber: StaticScreenGrabber(isHidden: isHidden) { screen.seed.flatMap { StaticScreenGrabber.sample(seed: $0) } },
            mail: mail
        )
        return Setup(environment: environment, clock: clock, notifications: notifications, mail: mail, screen: screen)
    }

    @Test("Nothing is taken without a running task")
    func needsRunningTask() async throws {
        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        #expect(await setup.environment.screenshots.state() == .waiting)
        #expect(await setup.environment.screenshots.runIfDue() == false)
        let task = try await setup.startTask()
        #expect(await setup.environment.screenshots.state() == .recording)
        _ = try await setup.environment.tasks.pause(task.id)
        #expect(await setup.environment.screenshots.runIfDue() == false)
        #expect(try await setup.captures().isEmpty)
    }

    @Test("A capture is a small HEIC that belongs to the running task")
    func storesSmallImage() async throws {
        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        let task = try await setup.startTask()
        #expect(await setup.environment.screenshots.runIfDue())

        let capture = try #require(try await setup.environment.screenshots.captures(for: task.id).first)
        let file = try #require(setup.environment.screenshots.file(for: capture))
        let data = try Data(contentsOf: file)
        #expect(file.pathExtension == "heic")
        #expect(data.count == capture.byteSize && data.count <= 150_000)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.heic")
        #expect(max(image.width, image.height) == 1600)
        #expect(try await setup.environment.screenshots.usage().count == 1)
        // Not again before the interval has passed.
        setup.clock.advance(minutes: 9)
        #expect(await setup.environment.screenshots.runIfDue() == false)
    }

    @Test("An unchanged screen is noted without a file")
    func unchangedScreen() async throws {
        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        _ = try await setup.startTask()
        await setup.environment.screenshots.runIfDue()
        setup.clock.advance(minutes: 10)
        #expect(await setup.environment.screenshots.runIfDue())
        setup.clock.advance(minutes: 10)
        setup.screen.seed = 2
        #expect(await setup.environment.screenshots.runIfDue())

        let captures = try await setup.captures()
        #expect(captures.map(\.isUnchanged) == [false, true, false])
        #expect(captures.map { $0.fileName != nil } == [true, false, true])
        #expect(captures[1].byteSize == 0)
    }

    @Test("Locked, on a break, paused, outside hours or off: nothing is taken")
    func respectsLimits() async throws {
        let locked = try await makeSetup(isHidden: true)
        defer { locked.cleanUp() }
        _ = try await locked.startTask()
        #expect(await locked.environment.screenshots.runIfDue() == false)

        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        _ = try await setup.startTask()
        let service = setup.environment.screenshots
        #expect(await service.runIfDue(isOnBreak: true) == false)

        let until = TestSupport.date("2026-03-02 11:00")
        try await setup.change { $0.screenshots.pausedUntil = until }
        #expect(await service.state() == .paused(until: until))
        #expect(await service.runIfDue() == false)

        setup.clock.set("2026-03-02 17:30")
        #expect(await service.runIfDue() == false)

        setup.clock.set("2026-03-03 10:00")
        try await setup.change { $0.screenshots.isEnabled = false }
        #expect(await service.state() == .off)
        #expect(await service.runIfDue() == false)
        #expect(try await service.captures(in: 0...100_000).isEmpty)
    }

    @Test("When there is nothing to show, nothing is stored")
    func emptyGrab() async throws {
        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        _ = try await setup.startTask()
        setup.screen.seed = nil
        #expect(await setup.environment.screenshots.runIfDue() == false)
        #expect(try await setup.captures().isEmpty)
        #expect(setup.notifications.pending.allSatisfy { $0.identifier != "screenshot" })
    }

    @Test("Every capture is announced, silently unless sound was asked for")
    func notification() async throws {
        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        let task = try await setup.startTask()
        await setup.environment.screenshots.runIfDue()
        let first = try #require(setup.notifications.pending.first { $0.identifier == "screenshot" })
        #expect(first.isSilent && first.isImmediate && first.body == task.title)

        try await setup.change { $0.screenshots.notifiesWithSound = true }
        setup.clock.advance(minutes: 10)
        await setup.environment.screenshots.runIfDue()
        #expect(setup.notifications.pending.first { $0.identifier == "screenshot" }?.isSilent == false)
    }

    @Test("Deleting removes the image but keeps the record")
    func delete() async throws {
        let setup = try await makeSetup()
        defer { setup.cleanUp() }
        _ = try await setup.startTask()
        await setup.environment.screenshots.runIfDue()
        let capture = try #require(try await setup.captures().first)
        let file = try #require(setup.environment.screenshots.file(for: capture))

        try await setup.environment.screenshots.delete([capture])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let record = try #require(try await setup.captures().first)
        #expect(record.id == capture.id && record.fileName == nil && record.byteSize == 0)
        #expect(record.deletedAt == setup.clock.now)
        #expect(record.stateText == "Deleted by the user")
    }

    @Test("Erasing all data removes the images too")
    func erase() async throws {
        let backups = FileManager.default.temporaryDirectory.appendingPathComponent("kynora-shots-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: backups) }
        let setup = try await makeSetup { $0.backup.folderPath = backups.path }
        defer { setup.cleanUp() }
        _ = try await setup.startTask()
        await setup.environment.screenshots.runIfDue()
        let folder = setup.environment.screenshots.folder
        #expect(FileManager.default.fileExists(atPath: folder.path))

        try await setup.environment.eraseData(.everything)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try await setup.captures().isEmpty)
    }

    @Test("The summary goes out once, to the chosen address, for review")
    func summary() async throws {
        let setup = try await makeSetup {
            $0.screenshots.email.isEnabled = true
            $0.screenshots.email.recipient = "lead@example.com"
            $0.screenshots.email.attachesScreenshots = true
        }
        defer { setup.cleanUp() }
        let service = setup.environment.screenshots
        // The first look only remembers when summaries were turned on.
        #expect(await service.sendSummaryIfDue() == false)
        let task = try await setup.startTask()
        await service.runIfDue()
        setup.clock.advance(minutes: 20)
        _ = try await setup.environment.tasks.pause(task.id)
        #expect(await service.sendSummaryIfDue() == false)

        setup.clock.set("2026-03-02 17:01")
        #expect(await service.sendSummaryIfDue())
        #expect(await service.sendSummaryIfDue() == false)

        let sent = await setup.mail.sent
        #expect(sent.count == 1)
        let mail = try #require(sent.first)
        #expect(mail.forReview && mail.message.recipient == "lead@example.com")
        #expect(mail.message.body.contains("\(task.title) · 20m (10:00–10:20)"))
        #expect(mail.message.body.contains("No task running: 09:00–10:00, 10:20–17:00"))
        #expect(mail.message.attachments.map(\.pathExtension) == ["jpg"])
        #expect(mail.message.attachments.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(try await setup.captures().first?.sentAt == setup.clock.now)
    }

    @Test("No summary while email is off, and no images unless asked")
    func summaryLimits() async throws {
        let setup = try await makeSetup { $0.screenshots.email.recipient = "lead@example.com" }
        defer { setup.cleanUp() }
        let service = setup.environment.screenshots
        let task = try await setup.startTask()
        await service.runIfDue()
        setup.clock.advance(minutes: 20)
        _ = try await setup.environment.tasks.pause(task.id)
        await service.sendSummaryIfDue()
        setup.clock.set("2026-03-02 17:01")
        #expect(await service.sendSummaryIfDue() == false)
        #expect(await setup.mail.sent.isEmpty)

        // Turned on in the evening, it starts with the next day.
        try await setup.change { $0.screenshots.email.isEnabled = true }
        #expect(await service.sendSummaryIfDue() == false)
        setup.clock.set("2026-03-03 17:01")
        #expect(await service.sendSummaryIfDue())
        let mail = try #require(await setup.mail.sent.first)
        #expect(mail.message.attachments.isEmpty)
        #expect(mail.message.body.hasPrefix("No task was running in this period."))
    }

    @Test("Imported settings never turn screenshots on")
    func importKeepsThemOff() async throws {
        let source = try await makeSetup { $0.defaultEstimateMinutes = 45 }
        defer { source.cleanUp() }
        let archive = try await source.environment.backup.exportArchive()

        let target = try await AppEnvironment.inMemory()
        try await target.importArchive(archive)
        #expect(target.settings.defaultEstimateMinutes == 45)
        #expect(!target.settings.screenshots.isEnabled)
        #expect(try await target.stack.settings.load().screenshots.isEnabled == false)

        // Someone who already agreed on this Mac keeps it.
        let agreed = try await makeSetup()
        defer { agreed.cleanUp() }
        try await agreed.environment.importArchive(archive)
        #expect(agreed.environment.settings.screenshots.isEnabled)
    }
}

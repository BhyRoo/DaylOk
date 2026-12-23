import Foundation
import os
import Domain
import Persistence

/// Composition root for everything below the UI.
///
/// Built once at launch and handed to the views; nothing in the UI constructs
/// a service or touches a repository directly.
public final class AppEnvironment: Sendable {
    private static let logger = Logger(subsystem: "com.kynora.app", category: "environment")

    let stack: DatabaseStack
    public let databaseURL: URL
    public let timeSource: any TimeSource
    public let settingsBox: SettingsBox
    public let notifications: any NotificationDelivering

    public let tasks: TaskService
    public let attachments: AttachmentService
    public let categoriesService: CategoryService
    public let planning: PlanningService
    public let recurring: RecurringService
    public let analytics: AnalyticsService
    public let export: ExportService
    public let reminders: ReminderScheduler
    public let overdueMonitor: OverdueMonitor
    public let backup: BackupService
    public let calendar: CalendarService
    public let calendarInbox: CalendarInbox
    public let attention: AttentionService
    public let autoBackup: AutoBackupService
    public let cloudBackup: CloudBackupService
    public let screenshots: ScreenshotService
    public let checklists: ChecklistService
    public let habits: HabitService
    public let projects: ProjectService
    public let insights: InsightService

    private init(
        stack: DatabaseStack,
        databaseURL: URL,
        timeSource: any TimeSource,
        settings: AppSettings,
        notifications: any NotificationDelivering,
        calendarSource: any CalendarEventSource,
        attachmentsRootDirectory: URL,
        automaticBackups: Bool = true,
        passwords: any PasswordStoring = MemoryPasswordStore(),
        cloudHome: URL? = nil,
        grabber: any ScreenGrabbing,
        mail: any MailSending
    ) {
        self.stack = stack
        self.databaseURL = databaseURL
        self.timeSource = timeSource
        self.notifications = notifications
        let box = SettingsBox(settings)
        self.settingsBox = box
        let calendarService = CalendarService(
            source: calendarSource,
            tasks: stack.tasks,
            settings: box,
            timeSource: timeSource
        )
        self.calendar = calendarService

        let scheduler = ReminderScheduler(
            reminders: stack.reminders,
            tasks: stack.tasks,
            sessions: stack.sessions,
            plans: stack.plans,
            events: { (try? await calendarService.events(in: $0)) ?? [] },
            delivery: notifications,
            timeSource: timeSource,
            settings: box
        )
        self.reminders = scheduler
        self.calendarInbox = CalendarInbox(
            calendar: calendarService, store: stack.calendarInbox, tasks: stack.tasks,
            reminders: scheduler, timeSource: timeSource, settings: box
        )

        let attachmentService = AttachmentService(store: stack.attachments, rootDirectory: attachmentsRootDirectory)
        self.attachments = attachmentService

        self.tasks = TaskService(
            tasks: stack.tasks,
            categories: stack.categories,
            sessions: stack.sessions,
            events: stack.events,
            notes: stack.notes,
            templates: stack.templates,
            writer: stack.writer,
            reminders: scheduler,
            attachments: attachmentService,
            timeSource: timeSource,
            settings: box
        )
        self.categoriesService = CategoryService(
            categories: stack.categories,
            tasks: stack.tasks,
            timeSource: timeSource
        )
        let planningService = PlanningService(
            tasks: stack.tasks,
            sessions: stack.sessions,
            notes: stack.notes,
            plans: stack.plans,
            writer: stack.writer,
            reminders: scheduler,
            timeSource: timeSource,
            settings: box
        )
        self.planning = planningService
        self.recurring = RecurringService(
            tasks: stack.tasks,
            templates: stack.templates,
            categories: stack.categories,
            writer: stack.writer,
            reminders: scheduler,
            timeSource: timeSource,
            settings: box
        )
        let analyticsService = AnalyticsService(
            tasks: stack.tasks,
            sessions: stack.sessions,
            plans: stack.plans,
            categories: stack.categories,
            timeSource: timeSource,
            settings: box
        )
        self.analytics = analyticsService
        let screenshotService = ScreenshotService(
            store: stack.captures, tasks: stack.tasks, sessions: stack.sessions, plans: stack.plans, writer: stack.writer,
            grabber: grabber, mail: mail, reminders: scheduler, timeSource: timeSource, settings: box,
            // Beside the attachments, so example data has its own.
            folder: attachmentsRootDirectory.deletingLastPathComponent().appendingPathComponent(
                attachmentsRootDirectory.lastPathComponent.replacingOccurrences(of: "Attachments", with: "Screenshots"), isDirectory: true
            )
        )
        self.screenshots = screenshotService
        self.export = ExportService(
            tasks: stack.tasks,
            sessions: stack.sessions,
            events: stack.events,
            notes: stack.notes,
            plans: stack.plans,
            categories: stack.categories,
            timeSource: timeSource,
            settings: box,
            captures: { try await screenshotService.reportCaptures(in: $0) }
        )
        self.overdueMonitor = OverdueMonitor(
            tasks: stack.tasks,
            scheduler: scheduler,
            timeSource: timeSource,
            settings: box
        )
        self.checklists = ChecklistService(
            checklists: stack.checklists, tasks: stack.tasks, writer: stack.writer, timeSource: timeSource
        )
        self.habits = HabitService(habits: stack.habits, writer: stack.writer, timeSource: timeSource)
        self.projects = ProjectService(
            projects: stack.projects, tasks: stack.tasks, writer: stack.writer, timeSource: timeSource, settings: box
        )
        self.insights = InsightService(
            tasks: stack.tasks, sessions: stack.sessions, plans: stack.plans, categories: stack.categories,
            analytics: analyticsService, planning: planningService, timeSource: timeSource, settings: box
        )
        let backupService = BackupService(stack: stack, databaseURL: databaseURL)
        self.backup = backupService
        self.attention = AttentionService(
            tasks: stack.tasks,
            sessions: stack.sessions,
            plans: stack.plans,
            reminders: scheduler,
            timeSource: timeSource,
            settings: box
        )
        let autoBackup = AutoBackupService(
            backup: backupService,
            attachmentsDirectory: attachmentsRootDirectory,
            timeSource: timeSource,
            settings: box,
            isAvailable: automaticBackups
        )
        self.autoBackup = autoBackup
        self.cloudBackup = CloudBackupService(
            backup: backupService, builder: autoBackup, attachmentsDirectory: attachmentsRootDirectory,
            timeSource: timeSource, settings: box, passwords: passwords, isAvailable: automaticBackups, home: cloudHome
        )
    }

    /// The real environment: on-disk database, system clock, macOS notifications.
    /// Opens whichever database `DatabaseMode.current` points at (the real
    /// one unless the user switched to example data in Settings). A freshly
    /// created example database is seeded with sample data immediately, so
    /// "look at example data" never needs a second step.
    public static func live(
        databaseURL: URL? = nil,
        notifications: (any NotificationDelivering)? = nil,
        calendarSource: (any CalendarEventSource)? = nil
    ) async throws -> AppEnvironment {
        let mode = DatabaseMode.current
        let resolvedDatabaseURL = databaseURL ?? mode.databaseURL
        let attachmentsDirectory = AttachmentService.defaultRootDirectory(for: mode)

        let stack = try await DatabaseStack.open(at: resolvedDatabaseURL)
        let settings = try await stack.settings.load()
        let environment = AppEnvironment(
            stack: stack,
            databaseURL: resolvedDatabaseURL,
            timeSource: SystemTimeSource(),
            settings: settings,
            notifications: notifications ?? UserNotificationService(),
            calendarSource: calendarSource ?? EventKitCalendarSource(),
            attachmentsRootDirectory: attachmentsDirectory,
            // Example data is disposable; never mix it into the user's backups.
            automaticBackups: mode == .real,
            passwords: KeychainPasswordStore(),
            cloudHome: FileManager.default.homeDirectoryForCurrentUser,
            grabber: SystemScreenGrabber(),
            mail: AppleMailSender()
        )

        if mode == .example, !DemoData.isLoaded(in: environment) {
            try await DemoData().seed(into: environment)
            logger.info("Seeded the example database")
        }

        logger.info("Environment ready (\(mode.rawValue, privacy: .public) database)")
        return environment
    }

    /// In-memory environment for tests and SwiftUI previews. Attachment
    /// *metadata* lives in the in-memory database like everything else, but
    /// attachment *files* always need a real location on disk — this uses a
    /// fresh temporary folder per environment so tests never touch the user's
    /// actual attachments.
    public static func inMemory(
        timeSource: any TimeSource = SystemTimeSource(),
        settings: AppSettings = .default,
        notifications: any NotificationDelivering = RecordingNotificationService(),
        calendarSource: any CalendarEventSource = StaticCalendarSource(),
        grabber: any ScreenGrabbing = StaticScreenGrabber(),
        mail: any MailSending = RecordingMailSender()
    ) async throws -> AppEnvironment {
        let stack = try await DatabaseStack.inMemory()
        try await stack.settings.save(settings)
        return AppEnvironment(
            stack: stack,
            databaseURL: URL(fileURLWithPath: ":memory:"),
            timeSource: timeSource,
            settings: settings,
            notifications: notifications,
            calendarSource: calendarSource,
            // A private folder per environment: files kept next to the
            // attachments (such as the demo-data manifest) must never be
            // shared between in-memory environments or with a previous run.
            attachmentsRootDirectory: URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("Kynora-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent("Attachments", isDirectory: true),
            grabber: grabber,
            mail: mail
        )
    }

    public var settings: AppSettings { settingsBox.current }

    /// Applies new settings everywhere: persisted, visible to the engines, and
    /// reflected in the notification schedule.
    public func updateSettings(_ settings: AppSettings) async throws {
        try await stack.settings.save(settings)
        settingsBox.update(settings)
        await reminders.rebuildAll()
    }

    /// Silences every reminder for a while; the bell keeps collecting them.
    public func pauseReminders(minutes: Int) async throws {
        var settings = settings
        let now = timeSource.now
        settings.pause = ReminderPause(from: now, until: now.addingTimeInterval(TimeInterval(minutes * 60)))
        try await updateSettings(settings)
    }

    /// Ends the pause — now, or because its time is up — and reports what came
    /// up meanwhile in one notification.
    public func resumeReminders() async throws {
        var settings = settings
        guard let pause = settings.pause else { return }
        settings.pause = nil
        try await updateSettings(settings)
        await reminders.notifyMissed(
            try await attention.items().filter { $0.since > pause.from },
            title: "while reminders were paused"
        )
    }

    /// Follows a change in the user's calendars: the bell, the meeting
    /// reminders and the notification about what is new.
    public func calendarDidChange() async {
        await calendarInbox.sync()
        await reminders.scheduleMeetings()
    }

    /// Replaces all data with a backup — a Kynora backup folder (database plus
    /// attachments) or a bare database file from an older version — then
    /// brings everything that caches data in memory up to date, so the
    /// restored data is live without a relaunch.
    ///
    /// Attachment files are added, never removed: a file that is already here
    /// stays, whatever the backup holds.
    /// A partial backup is merged instead: nothing here is removed. An
    /// encrypted one needs its password.
    public func restoreBackup(from url: URL, password: String? = nil) async throws {
        if BackupPackage.isEncrypted(url) {
            let fileManager = FileManager.default
            let scratch = fileManager.temporaryDirectory.appendingPathComponent("kynora-restore-\(UUID().uuidString)", isDirectory: true)
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? fileManager.removeItem(at: scratch) }
            let zip = scratch.appendingPathComponent("backup.zip")
            try BackupCipher.decrypt(url, to: zip, password: password ?? "")
            let package = scratch.appendingPathComponent("backup.\(BackupPackage.fileExtension)", isDirectory: true)
            try await BackupPackage.runDitto(["-x", "-k", zip.path, package.path])
            try fileManager.removeItem(at: zip)
            return try await restoreBackup(from: package)
        }
        let isPartial = BackupPackage.manifest(at: url)?.isPartial == true
        if isPartial {
            try await backup.importArchive(try Data(contentsOf: url.appendingPathComponent(BackupPackage.archiveName)))
        } else {
            try await backup.restore(from: BackupPackage.databaseURL(in: url))
        }
        // The data is in place from here on, so it goes live even if copying
        // the files fails.
        var copyFailure: (any Error)?
        do {
            try BackupPackage.restoreAttachments(from: url, to: attachments.rootDirectory)
        } catch {
            copyFailure = error
        }
        try await reloadAfterDataReplacement()
        if let copyFailure {
            throw DomainError.persistence(
                "Your data was restored, but some attachment files could not be copied: \(copyFailure.localizedDescription)"
            )
        }
    }

    /// Imports a JSON archive (which can carry settings) and refreshes the
    /// same in-memory state as a restore.
    public func importArchive(_ data: Data) async throws {
        try await backup.importArchive(data)
        try await reloadAfterDataReplacement()
    }

    /// Erases the user's data, after a complete backup of it. When that backup
    /// fails nothing is erased. Returns where the backup is.
    @discardableResult
    public func eraseData(_ scope: EraseScope) async throws -> URL {
        let safetyCopy = try await autoBackup.backUpBeforeErasing()
        try await stack.erase(scope)
        // The rows are gone; files without a row are unreachable.
        let fileManager = FileManager.default
        for leftover in [attachments.rootDirectory, screenshots.folder, DemoData.manifestURL(for: self)]
        where fileManager.fileExists(atPath: leftover.path) {
            do {
                try fileManager.removeItem(at: leftover)
            } catch {
                Self.logger.error("Could not remove \(leftover.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        await screenshots.forgetLast()
        try await reloadAfterDataReplacement()
        Self.logger.info("Erased data (\(scope.rawValue, privacy: .public))")
        return safetyCopy
    }

    /// Removes sample tasks an older version put among the user's own, after
    /// a complete backup. Everything else stays.
    @discardableResult
    public func removeSampleData() async throws -> URL {
        let safetyCopy = try await autoBackup.backUpBeforeErasing()
        try await DemoData().removeSampleData(from: self)
        await reminders.rebuildAll()
        return safetyCopy
    }

    private func reloadAfterDataReplacement() async throws {
        var restored = try await stack.settings.load()
        // Screenshots are agreed to on this Mac, never through a file.
        // The same goes for whom the summaries are sent to.
        let agreed = settings.screenshots
        var screenshotPreferences = restored.screenshots
        if !agreed.isEnabled { screenshotPreferences.isEnabled = false }
        if !agreed.email.isEnabled || agreed.email.recipient != screenshotPreferences.email.recipient {
            screenshotPreferences.email.isEnabled = false
        }
        if screenshotPreferences != restored.screenshots {
            restored.screenshots = screenshotPreferences
            try await stack.settings.save(restored)
        }
        settingsBox.update(restored)
        await performStartupMaintenance()
    }

    /// Work that must happen once per launch: materialise due recurring
    /// occurrences and resynchronise reminders.
    ///
    /// `missedSince` is set when the Mac was off since then: whatever came up
    /// in between is reported once, together.
    public func performStartupMaintenance(missedSince: Date? = nil) async {
        do {
            let purged = try await tasks.purgeExpiredTrash()
            if purged > 0 { Self.logger.info("Removed \(purged) expired task(s) from the Trash") }
        } catch {
            Self.logger.error("Emptying expired Trash failed: \(error.localizedDescription, privacy: .public)")
        }
        do {
            let generated = try await recurring.generateOccurrences()
            if generated > 0 { Self.logger.info("Generated \(generated) recurring task(s) at launch") }
        } catch {
            Self.logger.error("Recurring generation failed: \(error.localizedDescription, privacy: .public)")
        }
        await reminders.rebuildAll()
        if let missedSince, let items = try? await attention.items() {
            await reminders.notifyMissed(items.filter { $0.since > missedSince })
        }
        _ = await overdueMonitor.check()
        await calendarInbox.sync()
    }

    /// Makes an automatic backup if one is due. Returns whether files changed.
    @discardableResult
    public func runAutomaticBackupIfDue() async -> Bool {
        let local = await autoBackup.runIfDue()
        if case let .failed(message, isFirst: true) = local { await reminders.notifyBackupFailed(message) }
        let cloud = await copyToCloudIfDue(afterLocalBackup: local == .succeeded)
        return local == .succeeded || cloud
    }

    /// "Back up now", followed by the cloud copy when that goes along.
    public func backUpNow() async throws {
        try await autoBackup.backUpNow()
        await copyToCloudIfDue(afterLocalBackup: true)
    }

    @discardableResult
    private func copyToCloudIfDue(afterLocalBackup: Bool) async -> Bool {
        switch await cloudBackup.runIfDue(afterLocalBackup: afterLocalBackup) {
        case .notDue: return false
        case .succeeded: return true
        case let .failed(message, isFirst):
            if isFirst { await reminders.notifyFailure(id: "cloud", title: "Cloud backup failed", message: message) }
            return false
        }
    }
}

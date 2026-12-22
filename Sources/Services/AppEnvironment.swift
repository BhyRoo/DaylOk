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

    private init(
        stack: DatabaseStack,
        databaseURL: URL,
        timeSource: any TimeSource,
        settings: AppSettings,
        notifications: any NotificationDelivering,
        calendarSource: any CalendarEventSource,
        attachmentsRootDirectory: URL
    ) {
        self.stack = stack
        self.databaseURL = databaseURL
        self.timeSource = timeSource
        self.notifications = notifications
        let box = SettingsBox(settings)
        self.settingsBox = box
        self.calendar = CalendarService(
            source: calendarSource,
            tasks: stack.tasks,
            settings: box,
            timeSource: timeSource
        )

        let scheduler = ReminderScheduler(
            reminders: stack.reminders,
            tasks: stack.tasks,
            delivery: notifications,
            timeSource: timeSource,
            settings: box
        )
        self.reminders = scheduler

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
        self.planning = PlanningService(
            tasks: stack.tasks,
            sessions: stack.sessions,
            notes: stack.notes,
            plans: stack.plans,
            writer: stack.writer,
            reminders: scheduler,
            timeSource: timeSource,
            settings: box
        )
        self.recurring = RecurringService(
            tasks: stack.tasks,
            templates: stack.templates,
            categories: stack.categories,
            writer: stack.writer,
            reminders: scheduler,
            timeSource: timeSource,
            settings: box
        )
        self.analytics = AnalyticsService(
            tasks: stack.tasks,
            sessions: stack.sessions,
            plans: stack.plans,
            categories: stack.categories,
            timeSource: timeSource,
            settings: box
        )
        self.export = ExportService(
            tasks: stack.tasks,
            sessions: stack.sessions,
            events: stack.events,
            notes: stack.notes,
            plans: stack.plans,
            categories: stack.categories,
            timeSource: timeSource,
            settings: box
        )
        self.overdueMonitor = OverdueMonitor(
            tasks: stack.tasks,
            scheduler: scheduler,
            timeSource: timeSource,
            settings: box
        )
        self.backup = BackupService(stack: stack, databaseURL: databaseURL)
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
            attachmentsRootDirectory: attachmentsDirectory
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
        calendarSource: any CalendarEventSource = StaticCalendarSource()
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
                .appendingPathComponent("Attachments", isDirectory: true)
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

    /// Replaces all data with a backup file, then brings everything that
    /// caches data in memory up to date — settings, reminders, recurring
    /// occurrences — so the restored data is live without a relaunch.
    public func restoreBackup(from url: URL) async throws {
        try await backup.restore(from: url)
        try await reloadAfterDataReplacement()
    }

    /// Imports a JSON archive (which can carry settings) and refreshes the
    /// same in-memory state as a restore.
    public func importArchive(_ data: Data) async throws {
        try await backup.importArchive(data)
        try await reloadAfterDataReplacement()
    }

    private func reloadAfterDataReplacement() async throws {
        settingsBox.update(try await stack.settings.load())
        await performStartupMaintenance()
    }

    /// Work that must happen once per launch: materialise due recurring
    /// occurrences and resynchronise reminders.
    public func performStartupMaintenance() async {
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
        _ = await overdueMonitor.check()
    }
}

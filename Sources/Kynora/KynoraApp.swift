import SwiftUI
import os
import Domain
import Persistence
import Services
import UI

/// Application entry point and composition root.
///
/// The environment (database, services) is built asynchronously at launch so
/// the window appears immediately instead of blocking on disk I/O.
@main
struct KynoraApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ViewState private var launch = LaunchModel()

    var body: some Scene {
        // A single `Window` (not `WindowGroup`): Kynora is a one-window app,
        // so `openWindow(id:)` from the menu bar brings this one forward
        // instead of ever creating a duplicate.
        Window("Kynora", id: "main") {
            LaunchView(model: launch, appDelegate: appDelegate)
                .frame(minWidth: 940, minHeight: 620)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            KynoraCommands(model: launch)
        }

        // Stays available after the window closes — see
        // AppDelegate.applicationShouldTerminateAfterLastWindowClosed and
        // Settings → General, which controls both of these.
        MenuBarExtra(
            "Kynora",
            systemImage: (launch.app?.hasRunningSession ?? false) ? "timer" : "checklist",
            isInserted: menuBarInsertedBinding
        ) {
            if let app = launch.app {
                MenuBarContentView().environment(app)
            } else {
                Text("Loading…")
            }
        }
        .menuBarExtraStyle(.menu)

        Settings {
            if let app = launch.app {
                SettingsView().environment(app)
            } else {
                ProgressView().frame(width: 420, height: 220)
            }
        }
    }

    private var menuBarInsertedBinding: Binding<Bool> {
        Binding(
            get: { launch.app?.settings.showsMenuBarExtra ?? true },
            set: { newValue in
                // SwiftUI calls this setter while it re-evaluates the scene, often
                // with the value it already has. Saving anyway bumped dataVersion,
                // which re-evaluated the scene again — hundreds of settings saves
                // and full UI reloads in a row at launch. Only save a real change.
                guard let app = launch.app, app.settings.showsMenuBarExtra != newValue else { return }
                let updatedSettings: AppSettings = {
                    var copy = app.settings
                    copy.showsMenuBarExtra = newValue
                    return copy
                }()
                Task {
                    await app.perform {
                        try await app.environment.updateSettings(updatedSettings)
                    }
                }
            }
        )
    }
}

/// Keeps Kynora running in the menu bar after its window closes, rather than
/// quitting like an ordinary single-window app. Toggled live from
/// Settings → General → "Keep running when the window is closed"; `LaunchView`
/// pushes the current setting into this property whenever it changes.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var keepsRunningWhenWindowClosed = true

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !keepsRunningWhenWindowClosed
    }
}

/// Holds the app-wide model while it is being built.
@MainActor
@Observable
final class LaunchModel {
    private let logger = Logger(subsystem: "com.kynora.app", category: "launch")

    var app: AppModel?
    var failure: String?

    func start() async {
        guard app == nil, failure == nil else { return }
        do {
            // Diagnostic: proves the real UserNotifications stack works inside
            // this signed bundle (permission state, scheduling, read-back).
            // `KYNORA_NOTIFICATION_SELFTEST=1 /Applications/Kynora.app/Contents/MacOS/Kynora`
            if ProcessInfo.processInfo.environment["KYNORA_NOTIFICATION_SELFTEST"] != nil {
                await NotificationSelfTest.run()
                NSApp.terminate(nil)
                return
            }

            // Snapshot mode runs against a throwaway database seeded with demo
            // data, so capturing the UI never touches the user's own records.
            if let directory = WindowSnapshots.requestedDirectory {
                let clock = SystemTimeSource()
                var settings = AppSettings.default
                settings.calendarSyncEnabled = true
                let environment = try await AppEnvironment.inMemory(
                    timeSource: clock,
                    settings: settings,
                    calendarSource: StaticCalendarSource(
                        events: DemoData.calendarEvents(today: clock.today, calendar: clock.calendar)
                    )
                )
                if ProcessInfo.processInfo.environment["KYNORA_SNAPSHOT_EMPTY"] == nil {
                    try await DemoData().seed(into: environment)
                }
                let model = AppModel(environment: environment)
                app = model
                Task { await WindowSnapshots.run(app: model, directory: directory) }
                return
            }

            // Data written under the app's previous name (DaylOk) moves to
            // the Kynora folder before anything opens a database.
            LegacyDataMigration.migrateIfNeeded()
            let environment = try await AppEnvironment.live()
            app = AppModel(environment: environment)
            logger.info("Kynora ready")
        } catch {
            failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            logger.error("Launch failed: \(self.failure ?? "", privacy: .public)")
        }
    }
}

struct LaunchView: View {
    @Bindable var model: LaunchModel
    var appDelegate: AppDelegate

    var body: some View {
        Group {
            if let app = model.app {
                RootView(app: app)
            } else if let failure = model.failure {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 30))
                        .foregroundStyle(.orange)
                    Text("Kynora could not open its database").font(.headline)
                    Text(failure)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    Button("Try again") {
                        model.failure = nil
                        Task { await model.start() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Opening your workspace…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await model.start() }
        // Keeps the app-delegate's quit-on-close behaviour in sync with the
        // user's setting every time settings load or change.
        .task(id: model.app?.dataVersion) {
            appDelegate.keepsRunningWhenWindowClosed = model.app?.settings.keepsRunningWhenWindowClosed ?? true
        }
    }
}

/// Native menu bar commands. Every important action has a keyboard path.
struct KynoraCommands: Commands {
    @Bindable var model: LaunchModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Quick Add Task…") { model.app?.openQuickAdd() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(model.app == nil)
        }

        CommandGroup(after: .newItem) {
            Button("Daily Review…") { model.app?.isReviewPresented = true }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Export Report…") { model.app?.destination = .reports }
                .keyboardShortcut("e", modifiers: .command)
        }

        CommandMenu("Go") {
            ForEach(Destination.allCases) { destination in
                Button(destination.title) { model.app?.destination = destination }
                    .keyboardShortcut(destination.shortcut, modifiers: .command)
            }
        }

        CommandGroup(replacing: .help) {
            Button("Kynora Help") {
                if let url = URL(string: "https://support.apple.com") { NSWorkspace.shared.open(url) }
            }
            .disabled(true)
        }
    }
}

/// Checks the notification pipeline end to end against the live macOS service.
///
/// Unit tests use a recording double, which cannot prove that the bundle is
/// signed correctly or that `UNUserNotificationCenter` accepts our requests —
/// this does.
enum NotificationSelfTest {
    @MainActor
    static func run() async {
        let service = UserNotificationService()
        print("bundle identifier: \(Bundle.main.bundleIdentifier ?? "none")")
        print("notification centre available: \(service.isAvailable)")

        var permission = await service.permission()
        print("permission: \(permission.rawValue)")
        if permission == .notDetermined {
            permission = await service.requestPermission()
            print("permission after request: \(permission.rawValue)")
        }

        let environment = try? await AppEnvironment.inMemory(notifications: service)
        guard let environment else {
            print("✗ could not build environment")
            return
        }
        guard let task = try? await environment.tasks.quickCapture(
            "Notification self test !critical today ~15m"
        ) else {
            print("✗ could not capture task")
            return
        }

        let startMinutes = environment.timeSource.calendar
            .minutesFromMidnight(Date().addingTimeInterval(20 * 60))
        _ = try? await environment.tasks.edit(task.id, TaskPatch(
            scheduledStartMinutes: .some(startMinutes),
            dueAt: .some(Date().addingTimeInterval(45 * 60))
        ))

        let stored = await environment.reminders.pendingReminders(taskID: task.id)
        let pending = await service.pendingIdentifiers()
        let delivered = stored.filter { pending.contains($0.id.rawValue) }

        print("reminders planned: \(stored.map { "\($0.kind.rawValue)@\($0.fireAt)" }.joined(separator: ", "))")
        print("accepted by macOS: \(delivered.count)/\(stored.count)")

        await environment.reminders.cancel(taskID: task.id)
        let remaining = await service.pendingIdentifiers()
        print("cancelled cleanly: \(stored.allSatisfy { !remaining.contains($0.id.rawValue) })")
        print(delivered.count == stored.count && !stored.isEmpty ? "✓ notification pipeline OK" : "✗ notification pipeline FAILED")
    }
}

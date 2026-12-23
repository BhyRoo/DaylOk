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
    @ViewState private var launch = LaunchModel.shared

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
            systemImage: menuBarSymbol,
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

    private var menuBarSymbol: String {
        guard let app = launch.app else { return "checklist" }
        if app.screenshotState == .recording { return "record.circle" }
        return app.hasRunningSession ? "timer" : "checklist"
    }

    private var menuBarInsertedBinding: Binding<Bool> {
        Binding(
            // Screenshots are never taken without a sign in the menu bar.
            get: { launch.app.map { $0.settings.showsMenuBarExtra || $0.settings.screenshots.isEnabled } ?? true },
            set: { newValue in
                // SwiftUI calls this setter while it re-evaluates the scene, often
                // with the value it already has. Saving anyway bumped dataVersion,
                // which re-evaluated the scene again — hundreds of settings saves
                // and full UI reloads in a row at launch. Only save a real change.
                guard let app = launch.app, !app.settings.screenshots.isEnabled, app.settings.showsMenuBarExtra != newValue else { return }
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
///
/// Also starts the app: the database, reminders and backups must run even when
/// macOS opens Kynora at login and no window is ever shown.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var keepsRunningWhenWindowClosed = true
    /// Opened at login into the menu bar only; ends when a window is shown.
    private var isHiddenStart = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NotificationResponder.shared.install()
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: nil
        )
    }

    @objc private func windowBecameKey(_ notification: Notification) { mainWindowShown() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Self.wasOpenedAtLogin, SessionHistory().startsHiddenAtLogin, WindowSnapshots.requestedDirectory == nil {
            isHiddenStart = true
            // SwiftUI has created the window by now or does so in this pass.
            closeMainWindow()
            DispatchQueue.main.async { self.closeMainWindow() }
        }
        Task { await LaunchModel.shared.start() }
    }

    private func closeMainWindow() {
        for window in NSApp.windows where window.identifier?.rawValue.hasPrefix("main") == true { window.close() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !keepsRunningWhenWindowClosed && !isHiddenStart
    }

    /// Once the window is really on screen, closing it follows the user's
    /// setting again, and the one-time offer has somewhere to appear.
    func mainWindowShown() {
        guard let app = LaunchModel.shared.app, app.hasVisibleMainWindow else { return }
        isHiddenStart = false
        app.offerSetupIfNeeded()
    }

    /// macOS marks the open event of a login item.
    private static var wasOpenedAtLogin: Bool {
        if ProcessInfo.processInfo.environment["KYNORA_SIMULATE_LOGIN"] != nil { return true }
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication
        else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

/// Holds the app-wide model while it is being built.
@MainActor
@Observable
final class LaunchModel {
    static let shared = LaunchModel()

    private let logger = Logger(subsystem: "com.kynora.app", category: "launch")
    @ObservationIgnored private var isStarting = false
    /// SwiftUI's `openWindow`, handed over by the menu commands, which exist
    /// even when no window does.
    @ObservationIgnored var openWindow: (() -> Void)?

    var app: AppModel?
    var failure: String?

    func start() async {
        guard app == nil, failure == nil, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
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
                settings.screenshots.isEnabled = true
                settings.screenshots.onlyWorkingHours = false
                settings.cloudBackup.isEnabled = true
                settings.cloudBackup.parts = [.plans, .notes, .settings]
                if ProcessInfo.processInfo.environment["KYNORA_SNAPSHOT_LIGHT"] != nil { settings.appearance = .light }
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
                let model = AppModel(environment: environment, history: nil)
                app = model
                await environment.screenshots.runIfDue()
                await model.bootstrap()
                Task { await WindowSnapshots.run(app: model, directory: directory) }
                return
            }

            // Data written under the app's previous name (DaylOk) moves to
            // the Kynora folder before anything opens a database.
            LegacyDataMigration.migrateIfNeeded()
            let environment = try await AppEnvironment.live()
            let model = AppModel(environment: environment)
            model.windowActivator.openWindow = { [weak self] in self?.openWindow?() }
            app = model
            await model.bootstrap()
            model.startBackgroundWork()
            NotificationResponder.shared.onResponse = { response in
                Task { await model.handle(response) }
            }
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
                    .task { appDelegate.mainWindowShown() }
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
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        let _ = model.openWindow = { openWindow(id: "main") }
        CommandGroup(replacing: .newItem) {
            Button("Quick Add Task…") { model.app?.openQuickAdd() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(model.app == nil)
        }

        CommandGroup(after: .newItem) {
            Button("Daily Review…") { model.app?.isReviewPresented = true }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Weekly Review…") { model.app?.router.isWeeklyReviewPresented = true }
                .keyboardShortcut("w", modifiers: [.command, .shift])
            Button("Export Report…") { model.app?.destination = .reports }
                .keyboardShortcut("e", modifiers: .command)
        }

        CommandGroup(after: .textEditing) {
            Button("Search Tasks and Notes…") {
                guard let app = model.app else { return }
                app.windowActivator.show()
                app.router.isSearchPresented = true
            }
            .keyboardShortcut("k", modifiers: .command)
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

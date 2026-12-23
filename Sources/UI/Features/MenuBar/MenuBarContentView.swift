import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class MenuBarModel {
    var running: [(task: WorkTask, session: WorkSession)] = []
    var upcoming: [WorkTask] = []
    var isLoading = true

    func load(_ app: AppModel) async {
        do {
            let running = try await app.environment.tasks.runningTasks()
            let runningIDs = Set(running.map(\.task.id))
            let today = try await app.environment.planning.tasks(on: app.today)
            try Task.checkCancellation()
            self.running = running
            upcoming = today.filter { $0.status.isOpen && !runningIDs.contains($0.id) }
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

/// What the menu bar status item shows.
///
/// Kynora keeps running after its window closes (see Settings → General), so
/// this menu is the one place the day stays visible and actionable — what is
/// running right now, what else is queued, and one tap to start, pause or
/// finish — without reopening the main window.
public struct MenuBarContentView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @ViewState private var model = MenuBarModel()

    public init() {}

    public var body: some View {
        Group {
            if !model.running.isEmpty {
                Section("Working on (\(model.running.count)/\(app.environment.tasks.maxRunningTasks))") {
                    ForEach(model.running, id: \.task.id) { running in
                        Text(running.task.title)
                        Text(elapsedLabel(running.session))
                        Button(TaskCommand.pause.title, systemImage: "pause") {
                            app.send(.pause, to: running.task.id)
                        }
                        Button("Mark Complete", systemImage: TaskCommand.complete.symbolName) {
                            app.send(.complete, to: running.task.id)
                        }
                    }
                }
                Divider()
            }

            if let focus = app.focus.session {
                Button("End Focus (until \(app.formattedTime(focus.focusEnds)))", systemImage: "timer") {
                    Task { await app.focus.stop(app: app) }
                }
                Divider()
            }

            if model.upcoming.isEmpty {
                Text(model.isLoading ? "Loading…" : "Nothing else planned today")
            } else {
                Section("Today") {
                    ForEach(model.upcoming.prefix(6)) { task in
                        Button(task.title, systemImage: symbol(for: task)) {
                            startFromMenu(task.id)
                        }
                    }
                }
            }

            Divider()
            if app.attention.count > 0 {
                Button("Reminders (\(app.attention.count))…", systemImage: "bell") {
                    bringMainWindowForward()
                    app.router.isAttentionPresented = true
                }
            }
            if let pause = app.settings.pause {
                Button("Resume Reminders (paused until \(app.formattedTime(pause.until)))", systemImage: "bell") {
                    Task { await app.resumeReminders() }
                }
            } else if app.settings.notificationsEnabled {
                Button("Pause Reminders for 1 Hour", systemImage: "bell.slash") {
                    Task { await app.pauseReminders(minutes: 60) }
                }
            }
            screenshotItems
            Button("Quick Add…", systemImage: "plus") { showQuickAdd() }
            Button("Open Kynora", systemImage: "arrow.up.forward.app") { bringMainWindowForward() }
            Button("Daily Review…", systemImage: "moon.stars") { showDailyReview() }
            Divider()
            Button("Settings…", systemImage: "gearshape") { openSettings() }
            Divider()
            Button("Quit Kynora", systemImage: "power") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        // Reload after every change anywhere in the app, so the menu never
        // shows a task that was already paused or completed elsewhere.
        .task(id: app.dataVersion) { await model.load(app) }
    }

    /// Always there while screenshots are on, so recording is never a secret.
    @ViewBuilder
    private var screenshotItems: some View {
        switch app.screenshotState {
        case .off: EmptyView()
        case .recording:
            Text("Recording: a screenshot every \(app.settings.screenshots.intervalMinutes) minutes")
            Button("Pause Screenshots for 1 Hour", systemImage: "pause.circle") { Task { await app.pauseScreenshots(minutes: 60) } }
        case .waiting:
            Text("Screenshots are on, not recording now")
            Button("Pause Screenshots for 1 Hour", systemImage: "pause.circle") { Task { await app.pauseScreenshots(minutes: 60) } }
        case .needsPermission:
            Text("Screenshots need permission from macOS")
        case let .paused(until):
            Button("Resume Screenshots (paused until \(app.formattedTime(until)))", systemImage: "record.circle") {
                Task { await app.pauseScreenshots(minutes: nil) }
            }
        }
    }

    private func symbol(for task: WorkTask) -> String {
        task.priority.requiresExplicitResolution ? "exclamationmark.circle" : "circle"
    }

    private func elapsedLabel(_ session: WorkSession) -> String {
        "Running for \(formatDuration(seconds: session.seconds(now: app.environment.timeSource.now)))"
    }

    private func showQuickAdd() {
        bringMainWindowForward()
        app.openQuickAdd()
    }

    private func showDailyReview() {
        bringMainWindowForward()
        app.isReviewPresented = true
    }

    /// Brings the main window in front of every app, creating it first if it
    /// was fully closed.
    ///
    /// `openWindow(id:)` alone only reorders Kynora's own windows relative to
    /// each other — it never activates the app, so when another app is
    /// frontmost the window can end up open but hidden behind it. Activating
    /// first, then reusing the live window Kynora already tracks, fixes that;
    /// `openWindow` is only the fallback for the genuinely-closed case.
    private func bringMainWindowForward() {
        app.bringMainWindowToFront()
        if !app.hasVisibleMainWindow {
            openWindow(id: "main")
        }
    }

    /// Starting from the menu can hit the running limit; the stop-which-task
    /// question is asked in the main window, so make sure it is on screen.
    private func startFromMenu(_ taskID: TaskID) {
        Task {
            await app.run(.start, on: taskID)
            if app.pendingStart != nil { bringMainWindowForward() }
        }
    }
}

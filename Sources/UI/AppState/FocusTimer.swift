import SwiftUI
import Domain
import Services

/// Runs one focus session: the task's own timer during the focus time, then a
/// break. The time worked is an ordinary work session.
@MainActor
@Observable
public final class FocusTimer {
    public private(set) var session: FocusSession?
    @ObservationIgnored private var waiting: Task<Void, Never>?

    public init() {}

    public func isWorking(at now: Date) -> Bool {
        if case .working = session?.phase(at: now) { return true }
        return false
    }

    /// Starts the task if it is not running yet.
    public func start(_ task: WorkTask, minutes: Int, app: AppModel) async {
        if task.status != .inProgress {
            guard await app.startTask(task.id) else { return }
        }
        let session = FocusSession(
            taskID: task.id, title: task.title, startedAt: app.environment.timeSource.now,
            focusMinutes: minutes, breakMinutes: app.settings.focusBreakMinutes
        )
        self.session = session
        await app.environment.reminders.scheduleFocus(session)
        waiting?.cancel()
        waiting = Task { [weak self, weak app] in
            // Checked every few seconds rather than once: the Mac may sleep.
            var isPaused = false
            while !Task.isCancelled, let self, let app, let session = self.session {
                switch session.phase(at: app.environment.timeSource.now) {
                case .working:
                    break
                case .onBreak where !isPaused, .over where !isPaused:
                    isPaused = true
                    await self.pauseWork(app)
                case .onBreak:
                    break
                case .over:
                    self.session = nil
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Ends the session; the task keeps running.
    public func stop(app: AppModel) async {
        waiting?.cancel()
        waiting = nil
        guard session != nil else { return }
        session = nil
        await app.environment.reminders.scheduleFocus(nil)
    }

    /// Pausing or finishing the task by hand ends its focus session.
    func taskChanged(app: AppModel) async {
        guard let session, isWorking(at: app.environment.timeSource.now) else { return }
        let running = (try? await app.environment.tasks.runningTasks()) ?? []
        guard self.session == session, !running.contains(where: { $0.task.id == session.taskID }) else { return }
        await stop(app: app)
    }

    private func pauseWork(_ app: AppModel) async {
        guard let id = session?.taskID,
              let running = try? await app.environment.tasks.runningTasks(), running.contains(where: { $0.task.id == id })
        else { return }
        await app.run(.pause, on: id)
    }
}

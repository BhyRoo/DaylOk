import Foundation
import Domain

/// Loads what the bell shows. The rules live in `AttentionBuilder`.
public struct AttentionService: Sendable {
    private let tasks: any TaskRepository
    private let sessions: any WorkSessionRepository
    private let plans: any DailyPlanRepository
    private let reminders: ReminderScheduler
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding

    init(
        tasks: any TaskRepository,
        sessions: any WorkSessionRepository,
        plans: any DailyPlanRepository,
        reminders: ReminderScheduler,
        timeSource: any TimeSource,
        settings: any SettingsProviding
    ) {
        self.tasks = tasks
        self.sessions = sessions
        self.plans = plans
        self.reminders = reminders
        self.timeSource = timeSource
        self.settings = settings
    }

    public func items() async throws -> [AttentionItem] {
        let now = timeSource.now
        let open = try await tasks.tasks(matching: .open())
        let running = open.filter { $0.status == .inProgress }.map(\.id)
        let worked = Dictionary(grouping: try await sessions.sessions(taskIDs: running), by: \.taskID)
        return AttentionBuilder(settings: settings.current, calendar: timeSource.calendar).items(
            openTasks: open,
            plan: try await plans.plan(day: timeSource.today),
            progress: worked.mapValues { WorkProgress(sessions: $0) },
            snoozed: try await reminders.snoozes(after: now),
            now: now
        )
    }
}

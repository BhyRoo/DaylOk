import Foundation
import os
import Domain

/// What the app needs to show about work that has slipped.
public struct OverdueSnapshot: Sendable {
    public let overdue: [WorkTask]
    public let delayed: [WorkTask]
    public let needingResolution: [WorkTask]

    public var isEmpty: Bool { overdue.isEmpty && delayed.isEmpty }
}

/// Periodically re-derives which tasks have slipped and notifies about the ones
/// that matter.
///
/// Nothing here mutates a task: a missed plan is reported, never auto-resolved.
public struct OverdueMonitor: Sendable {
    private let logger = Logger(subsystem: "com.daylok.app", category: "overdue")
    private let tasks: any TaskRepository
    private let notifier: any OverdueNotifying
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding

    public init(
        tasks: any TaskRepository,
        scheduler: any OverdueNotifying,
        timeSource: any TimeSource,
        settings: any SettingsProviding
    ) {
        self.tasks = tasks
        self.notifier = scheduler
        self.timeSource = timeSource
        self.settings = settings
    }

    public func snapshot() async throws -> OverdueSnapshot {
        let open = try await tasks.tasks(matching: .open())
        let scheduler = TaskScheduler(timeSource: timeSource, settings: settings.current)
        let calendar = timeSource.calendar
        let now = timeSource.now

        let overdue = open.filter { $0.isOverdue(at: now, calendar: calendar) }
        let delayed = open.filter {
            !$0.isOverdue(at: now, calendar: calendar) && $0.isCarryOverCandidate(at: now, calendar: calendar)
        }
        return OverdueSnapshot(
            overdue: scheduler.activeOrder(overdue),
            delayed: scheduler.activeOrder(delayed),
            needingResolution: scheduler.requiringResolution(open)
        )
    }

    /// One check. The caller decides the cadence — see `OverdueWatcher`.
    @discardableResult
    public func check() async -> OverdueSnapshot? {
        do {
            let snapshot = try await snapshot()
            await notifier.notifyOverdue(snapshot.overdue)
            return snapshot
        } catch {
            logger.error("Overdue check failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

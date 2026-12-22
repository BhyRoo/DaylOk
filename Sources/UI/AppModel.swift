import SwiftUI
import Domain
import Services

/// Which screen the sidebar is showing.
public enum Destination: String, Hashable, CaseIterable, Identifiable {
    case dashboard
    case backlog
    /// The day in progress. Until today's plan is confirmed this asks the
    /// user to plan the day (in the Today Planning sheet); afterwards it is
    /// the workload: the day's Gantt timeline, running work and the plan.
    case today
    case upcoming
    case recurring
    case reports
    case trash

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .backlog: "Backlog"
        case .today: "Today"
        case .upcoming: "Upcoming"
        case .recurring: "Recurring"
        case .reports: "Reports"
        case .trash: "Trash"
        }
    }

    public var symbolName: String {
        switch self {
        case .dashboard: "square.grid.2x2"
        case .backlog: "tray"
        case .today: "sun.max"
        case .upcoming: "calendar"
        case .recurring: "repeat"
        case .reports: "chart.bar.xaxis"
        case .trash: "trash"
        }
    }

    public var shortcut: KeyEquivalent {
        switch self {
        case .dashboard: "1"
        case .backlog: "2"
        case .today: "3"
        case .upcoming: "4"
        case .recurring: "5"
        case .reports: "6"
        case .trash: "7"
        }
    }
}

/// Application-wide coordinator.
///
/// The state itself lives in small focused objects — `Router` (navigation and
/// presentation), `ErrorPresenter`, `RunningClock` and `MainWindowActivator` —
/// and AppModel forwards to them, so views keep using `app.destination`,
/// `app.tick` and friends through `@Environment(AppModel.self)`.
///
/// Feature-specific data deliberately lives in the feature models, not here.
@MainActor
@Observable
public final class AppModel {
    public let environment: AppEnvironment
    public let router: Router
    public let errors: ErrorPresenter
    public let clock: RunningClock
    public let windowActivator: MainWindowActivator

    public var categories: [TaskCategory] = []
    public var notificationPermission: NotificationPermission = .notDetermined

    /// The task just moved to the Trash, for the "Undo" banner. Cleared when
    /// it is restored or the banner times out.
    public var recentlyTrashed: WorkTask?

    /// Bumped after every mutation; views reload when it changes.
    public private(set) var dataVersion = 0

    public var settings: AppSettings { environment.settings }
    public var today: EpochDay { environment.timeSource.today }
    public var calendar: Calendar { environment.timeSource.calendar }

    public init(environment: AppEnvironment) {
        self.environment = environment
        self.router = Router()
        self.errors = ErrorPresenter()
        self.clock = RunningClock()
        self.windowActivator = MainWindowActivator()
    }

    // MARK: - Forwarding (kept so existing views need no changes)

    public var destination: Destination {
        get { router.destination }
        set { router.destination = newValue }
    }

    public var selectedTaskID: TaskID? {
        get { router.selectedTaskID }
        set { router.selectedTaskID = newValue }
    }

    public var isQuickAddPresented: Bool {
        get { router.isQuickAddPresented }
        set { router.isQuickAddPresented = newValue }
    }

    public var isReviewPresented: Bool {
        get { router.isReviewPresented }
        set { router.isReviewPresented = newValue }
    }

    public var pendingStart: PendingStart? {
        get { router.pendingStart }
        set { router.pendingStart = newValue }
    }

    public var errorMessage: String? {
        get { errors.message }
        set { errors.message = newValue }
    }

    public var tick: Int { clock.tick }
    public var hasRunningSession: Bool { clock.hasRunningSession }

    public var mainWindow: NSWindow? {
        get { windowActivator.window }
        set { windowActivator.window = newValue }
    }

    public var hasVisibleMainWindow: Bool { windowActivator.hasVisibleWindow }

    public func advanceTick() { clock.advance() }

    public func bringMainWindowToFront() { windowActivator.bringToFront() }

    public func openQuickAdd() { router.isQuickAddPresented = true }

    /// Opens Quick Add with its Date already set to `day`.
    public func openQuickAdd(on day: EpochDay) {
        router.quickAddDay = day
        router.isQuickAddPresented = true
    }

    /// Opens the Today Planning sheet, placing `focusTaskID` if given.
    public func openPlanning(focusing focusTaskID: TaskID? = nil) {
        router.planning = PlanningRequest(focusTaskID: focusTaskID)
    }

    public var planningRequest: PlanningRequest? {
        get { router.planning }
        set { router.planning = newValue }
    }

    // MARK: - Lifecycle

    public func bootstrap() async {
        await reloadCategories()
        await refreshRunningSession()
        await environment.performStartupMaintenance()
        notificationPermission = await environment.notifications.permission()
        dataVersion += 1
    }

    public func reloadCategories() async {
        do {
            categories = try await environment.categoriesService.all()
        } catch {
            present(error)
        }
    }

    public func category(_ id: CategoryID?) -> TaskCategory? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }

    public var categoryLookup: [CategoryID: TaskCategory] {
        Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
    }

    // MARK: - Mutations

    /// Runs a mutation, surfaces any failure to the user, and tells every
    /// screen to refresh. Errors are never swallowed.
    @discardableResult
    public func perform(_ operation: @Sendable () async throws -> Void) async -> Bool {
        await performReturning(operation) != nil
    }

    /// Like `perform(_:)`, but hands back the operation's result (`nil` when
    /// it failed and the error has been shown).
    public func performReturning<Value: Sendable>(
        _ operation: @Sendable () async throws -> Value
    ) async -> Value? {
        do {
            let value = try await operation()
            await didMutate()
            return value
        } catch {
            present(error)
            return nil
        }
    }

    /// The one entry point for task lifecycle actions. Returns `false` when
    /// the command failed or is waiting on the user (a start that hit the
    /// running limit).
    @discardableResult
    public func run(_ command: TaskCommand, on taskID: TaskID) async -> Bool {
        let tasks = environment.tasks
        let planning = environment.planning
        switch command {
        case .start:
            return await startTask(taskID)
        case .pause:
            return await perform { _ = try await tasks.pause(taskID) }
        case .complete:
            return await perform { _ = try await tasks.complete(taskID) }
        case .reopen:
            return await perform { _ = try await tasks.reopen(taskID) }
        case let .cancel(reason):
            return await perform { _ = try await tasks.cancel(taskID, reason: reason) }
        case .moveToTrash:
            guard let trashed = await performReturning({ try await tasks.moveToTrash(taskID) }) else { return false }
            if router.selectedTaskID == taskID { router.selectedTaskID = nil }
            recentlyTrashed = trashed
            return true
        case .restoreFromTrash:
            let succeeded = await perform { _ = try await tasks.restoreFromTrash(taskID) }
            if succeeded, recentlyTrashed?.id == taskID { recentlyTrashed = nil }
            return succeeded
        case .deletePermanently:
            let succeeded = await perform { try await tasks.delete(taskID) }
            if succeeded, router.selectedTaskID == taskID { router.selectedTaskID = nil }
            return succeeded
        case let .changePriority(priority):
            return await perform { _ = try await tasks.changePriority(taskID, to: priority) }
        case let .plan(day):
            let succeeded = await perform { _ = try await planning.addToPlan(taskID, day: day) }
            // Moving something into today opens Today Planning on it, so its
            // time is chosen against the day's Gantt instead of left blank.
            if succeeded, day == today, router.planning == nil {
                openPlanning(focusing: taskID)
            }
            return succeeded
        case .removeFromPlan:
            return await perform { try await planning.removeFromPlan(taskID) }
        }
    }

    /// Fire-and-forget form of `run(_:on:)` for button actions.
    public func send(_ command: TaskCommand, to taskID: TaskID) {
        Task { await run(command, on: taskID) }
    }

    /// Starts a task. When the running limit is reached nothing changes:
    /// `pendingStart` is set so the user can choose which running task to
    /// stop first.
    @discardableResult
    public func startTask(_ taskID: TaskID) async -> Bool {
        do {
            _ = try await environment.tasks.start(taskID)
            await didMutate()
            return true
        } catch let limit as RunningLimitReached {
            let title = (try? await environment.queries.task(id: taskID))?.title ?? String(localized: "this task")
            bringMainWindowToFront()
            router.pendingStart = PendingStart(taskID: taskID, title: title, running: limit.running, limit: limit.limit)
            return false
        } catch {
            present(error)
            return false
        }
    }

    /// Pauses `stopping`, then starts the pending task.
    public func confirmPendingStart(stopping: TaskID) async {
        guard let pending = router.pendingStart else { return }
        router.pendingStart = nil
        await perform { _ = try await self.environment.tasks.start(pending.taskID, stopping: stopping) }
    }

    private func didMutate() async {
        await refreshRunningSession()
        dataVersion += 1
    }

    // MARK: - Errors

    /// Shows `error` to the user: in the main window's alert, or — when the
    /// window has been closed and only the menu bar is left — in a
    /// standalone alert so the failure is still visible.
    public func present(_ error: any Error) {
        if windowActivator.isWindowClosed {
            errors.presentDetached(error)
        } else {
            errors.present(error)
        }
    }

    // MARK: - Services

    public func requestNotificationPermission() async {
        notificationPermission = await environment.notifications.requestPermission()
        if notificationPermission == .authorised {
            await environment.reminders.rebuildAll()
        }
    }

    public func refreshRunningSession() async {
        let isRunning = (try? await environment.tasks.runningTask()) != nil
        clock.setRunning(isRunning)
    }

    // MARK: - Formatting

    public func dayLabel(_ day: EpochDay) -> String {
        TaskSuggestionEngine.dayLabel(day, calendar: calendar, now: environment.timeSource.now)
    }

    public func formattedDate(_ day: EpochDay, style: DateFormatter.Style = .medium) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = style
        formatter.timeStyle = .none
        return formatter.string(from: calendar.date(from: day))
    }

    public func formattedTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// A day's working hours: its plan's own, else the settings'.
    public func workingHours(_ plan: DailyPlan?) -> WorkingHours {
        plan?.workingHours(settings: settings) ?? WorkingHours(settings: settings)
    }

    public func formattedMinutesOfDay(_ minutes: Int) -> String {
        let date = calendar.date(day: today, minutesFromMidnight: minutes)
        return formattedTime(date)
    }
}

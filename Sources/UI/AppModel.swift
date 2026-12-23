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
    case habits
    case projects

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
        case .habits: "Habits"
        case .projects: "Projects"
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
        case .habits: "leaf"
        case .projects: "flag.pattern.checkered"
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
        case .habits: "8"
        case .projects: "9"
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
    public let attention: AttentionCenter
    public let history: SessionHistory
    public let focus = FocusTimer()
    @ObservationIgnored private let quickAddPanel = QuickAddPanel()
    /// The global shortcut belongs to another app.
    public private(set) var isHotKeyTaken = false
    /// What the menu bar shows about periodic screenshots.
    public private(set) var screenshotState = ScreenshotService.State.off
    @ObservationIgnored private var background: [Task<Void, Never>] = []
    @ObservationIgnored private var followUp: Task<Void, Never>?

    public var categories: [TaskCategory] = []
    public var notificationPermission: NotificationPermission = .notDetermined

    /// The tasks just moved to the Trash together, for the "Undo" banner.
    /// Cleared when they are restored or the banner times out.
    public var recentlyTrashed: [WorkTask] = []

    /// Bumped after every mutation; views reload when it changes.
    public private(set) var dataVersion = 0

    public var settings: AppSettings { environment.settings }
    public var today: EpochDay { environment.timeSource.today }
    public var calendar: Calendar { environment.timeSource.calendar }

    /// `history` is `nil` for throwaway data (snapshots): nothing is remembered.
    public init(environment: AppEnvironment, history: SessionHistory? = SessionHistory()) {
        self.environment = environment
        self.history = history ?? SessionHistory(suiteName: "com.kynora.app.scratch")
        self.attention = AttentionCenter(remembersSeen: history != nil)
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
        await environment.performStartupMaintenance(missedSince: SessionHistory.missedSince(
            lastActive: history.lastActive, bootedAt: SessionHistory.bootedAt
        ))
        // A focus session does not outlive the app; neither do its notifications.
        await environment.reminders.scheduleFocus(nil)
        notificationPermission = await environment.notifications.permission()
        applyAppearance()
        dataVersion += 1
        await attention.reload(self)
    }

    /// Everything that must keep going without a window: the timer, the bell,
    /// automatic backups and noticing a new day or a waking Mac.
    public func startBackgroundWork() {
        guard background.isEmpty else { return }
        registerHotKey()
        background = [
            Task { await clock.run() },
            Task { [weak self] in
                var day = self?.today
                while !Task.isCancelled {
                    guard let self else { return }
                    history.lastActive = environment.timeSource.now
                    if day != today {
                        day = today
                        await refreshSchedule()
                    }
                    if let pause = settings.pause, pause.until <= environment.timeSource.now { await resumeReminders() }
                    await attention.reload(self)
                    await environment.runAutomaticBackupIfDue()
                    // Shown before the first image is taken.
                    await refreshScreenshotState()
                    if await environment.screenshots.runIfDue(isOnBreak: isOnBreak) { dataVersion += 1 }
                    await environment.screenshots.sendSummaryIfDue()
                    try? await Task.sleep(for: .seconds(30))
                }
            },
            Task { [weak self] in
                for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didWakeNotification).map({ _ in }) {
                    // Let macOS show what came due during sleep before the
                    // pending notifications are replaced.
                    try? await Task.sleep(for: .seconds(5))
                    await self?.refreshSchedule()
                }
            },
            Task { [weak self] in
                guard let changes = self?.environment.calendar.changes() else { return }
                // macOS reports one sync as many changes: newest only, after a pause.
                for await _ in changes {
                    try? await Task.sleep(for: .seconds(2))
                    await self?.calendarDidChange()
                }
            },
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .NSSystemTimeZoneDidChange).map({ _ in }) {
                    await self?.refreshSchedule()
                }
            },
        ]
    }

    private var isOnBreak: Bool {
        if case .onBreak = focus.session?.phase(at: environment.timeSource.now) { return true }
        return false
    }

    public func refreshScreenshotState() async {
        var state = await environment.screenshots.state()
        if state == .recording, isOnBreak { state = .waiting }
        if state != screenshotState { screenshotState = state }
    }

    /// `nil` resumes.
    public func pauseScreenshots(minutes: Int?) async {
        var settings = settings
        settings.screenshots.pausedUntil = minutes.map { environment.timeSource.now.addingTimeInterval(TimeInterval($0 * 60)) }
        let changed = settings
        await perform { try await self.environment.updateSettings(changed) }
    }

    private func refreshSchedule() async {
        await environment.performStartupMaintenance()
        dataVersion += 1
        await attention.reload(self)
    }

    /// Acts on a click or button in a macOS notification.
    public func handle(_ response: NotificationResponse) async {
        let taskID = response.taskID
        switch response.action {
        case .planNow:
            windowActivator.show()
            openPlanning()
        case .review:
            windowActivator.show()
            isReviewPresented = true
        case .start:
            guard let taskID else { return }
            await run(.start, on: taskID)
            // The running limit is asked about in the window.
            if pendingStart != nil { windowActivator.show() }
        case .complete:
            if let taskID { await run(.complete, on: taskID) }
        case .pause:
            if let taskID { await run(.pause, on: taskID) }
        case .snooze:
            if let eventID = response.eventID {
                await environment.reminders.snoozeMeeting(eventID)
            } else if let kind = response.kind {
                await snooze(kind, taskID: taskID)
            }
        case .moveToTomorrow:
            if let taskID { await moveToTomorrow(taskID) }
        case .join:
            // Looked up again: the notification only carries the event's id.
            if let eventID = response.eventID, let event = await event(eventID), let link = MeetingLink.find(in: event) {
                NSWorkspace.shared.open(link)
            }
        case .keepGoing:
            break
        case nil:
            await open(response)
        }
    }

    private func open(_ response: NotificationResponse) async {
        windowActivator.show()
        switch response.category {
        case .planning: openPlanning()
        case .review: isReviewPresented = true
        case .digest, .incoming: router.isAttentionPresented = true
        case .meeting, .meetingWithoutLink:
            if let eventID = response.eventID, let event = await event(eventID) { showUpcoming(calendar.epochDay(for: event.start)) }
        default:
            if let taskID = response.taskID, let task = try? await environment.queries.task(id: taskID) {
                show(task)
            }
        }
    }

    /// A meeting of the next days, as it is in the calendar now.
    private func event(_ id: String) async -> CalendarEvent? {
        try? await environment.calendar.events(in: today...today.adding(days: 3)).first { $0.id == id }
    }

    /// Opens Upcoming with `day` listed in the side panel.
    public func showUpcoming(_ day: EpochDay) {
        router.selectedTaskID = nil
        router.upcomingDay = day
        router.isDayPanelOpen = true
        destination = .upcoming
    }

    /// The user's calendars changed: every page that shows events reloads.
    public func calendarDidChange() async {
        await environment.calendarDidChange()
        dataVersion += 1
        await attention.reload(self)
    }

    public func pauseReminders(minutes: Int) async {
        await perform { try await self.environment.pauseReminders(minutes: minutes) }
    }

    public func resumeReminders() async {
        await perform { try await self.environment.resumeReminders() }
    }

    /// Opens a task on the page it lives on.
    public func show(_ task: WorkTask) {
        guard !task.isTrashed else {
            destination = .trash
            return
        }
        switch task.plannedDay {
        case nil: router.show(task.id, in: .backlog)
        case today: router.show(task.id, in: .today)
        default:
            router.isDayPanelOpen = true
            router.show(task.id, in: .upcoming)
        }
    }

    /// Runs an operation that removes many tasks at once, then lets go of
    /// everything on screen that may have pointed at one of them. Returns
    /// where the safety backup is, or `nil` when it failed (already shown).
    public func eraseData(_ operation: @Sendable () async throws -> URL) async -> URL? {
        let safetyCopy = await performReturning(operation)
        guard safetyCopy != nil else { return nil }
        router.selectedTaskID = nil
        router.pendingStart = nil
        router.planning = nil
        recentlyTrashed = []
        await reloadCategories()
        return safetyCopy
    }

    public func snooze(_ kind: Reminder.Kind, taskID: TaskID?) async {
        await perform { try await self.environment.reminders.snooze(kind, taskID: taskID) }
    }

    public func moveToTomorrow(_ taskID: TaskID) async {
        let tomorrow = today.adding(days: 1)
        await perform { _ = try await self.environment.planning.addToPlan(taskID, day: tomorrow) }
    }

    /// Offers opening at login and automatic backups, once.
    public func offerSetupIfNeeded() {
        guard !history.hasOfferedSetup, Bundle.main.bundleIdentifier != nil, DatabaseMode.current == .real else { return }
        history.hasOfferedSetup = true
        guard LoginItemService.status == .disabled || !settings.backup.isEnabled else { return }
        router.isSetupOfferPresented = true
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
            recentlyTrashed = [trashed]
            return true
        case .restoreFromTrash:
            let succeeded = await perform { _ = try await tasks.restoreFromTrash(taskID) }
            if succeeded { recentlyTrashed.removeAll { $0.id == taskID } }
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

    /// Runs one action on many tasks. Tasks it does not fit are left alone.
    public func run(_ action: BulkAction, on ids: Set<TaskID>) async {
        let tasks = environment.tasks
        guard let changed = await performReturning({ try await tasks.perform(action, on: Array(ids)) }) else { return }
        switch action {
        case .moveToTrash:
            recentlyTrashed = changed
            if let selected = router.selectedTaskID, ids.contains(selected) { router.selectedTaskID = nil }
        case .restoreFromTrash, .deletePermanently:
            recentlyTrashed.removeAll { ids.contains($0.id) }
        default:
            break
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

    private func applyAppearance() {
        let appearance: NSAppearance? = switch settings.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        if NSApp.appearance?.name != appearance?.name { NSApp.appearance = appearance }
    }

    /// Only the running app claims it, never a snapshot or test model.
    private func registerHotKey() {
        let isOurs = HotKeyCenter.shared.register(settings.quickAddHotKey) { [weak self] in
            guard let self else { return }
            quickAddPanel.toggle(app: self)
        }
        if isHotKeyTaken == isOurs { isHotKeyTaken = !isOurs }
    }

    private func didMutate() async {
        await refreshRunningSession()
        applyAppearance()
        if !background.isEmpty { registerHotKey() }
        await focus.taskChanged(app: self)
        await refreshScreenshotState()
        dataVersion += 1
        history.startsHiddenAtLogin = settings.startsHiddenAtLogin && settings.showsMenuBarExtra
        // Not awaited: the button the user pressed should not wait for the
        // bell and the notification schedule. A newer change replaces it.
        followUp?.cancel()
        followUp = Task {
            await attention.reload(self)
            guard !Task.isCancelled else { return }
            _ = await environment.overdueMonitor.check()
            guard !Task.isCancelled else { return }
            await environment.reminders.scheduleRoutines()
        }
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

    /// The user can change it in System Settings while Kynora runs.
    public func refreshNotificationPermission() async {
        notificationPermission = await environment.notifications.permission()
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

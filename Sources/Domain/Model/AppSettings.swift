import Foundation

/// A break from every reminder, started from the menu bar.
public struct ReminderPause: Hashable, Codable, Sendable {
    public var from: Date
    public var until: Date

    public init(from: Date, until: Date) {
        self.from = from
        self.until = until
    }
}

/// User preferences. Business rules read thresholds from here rather than
/// hardcoding them, so planning behaviour stays configurable.
public struct AppSettings: Hashable, Codable, Sendable {
    public var workdayStartMinutes: Int
    public var workdayEndMinutes: Int
    public var defaultEstimateMinutes: Int
    public var maxCriticalTasksPerDay: Int
    public var maxHighPriorityTasksPerDay: Int
    public var workingWeekdays: Set<Weekday>

    public var notificationsEnabled: Bool
    public var taskStartRemindersEnabled: Bool
    public var deadlineRemindersEnabled: Bool
    public var overdueRemindersEnabled: Bool
    public var morningPlanningReminderEnabled: Bool
    public var dailyReviewReminderEnabled: Bool
    /// Minutes before the working day ends that the review reminder fires.
    public var reviewLeadMinutes: Int
    public var deadlineLeadMinutes: Int

    public var recommendationMinimumOccurrences: Int
    public var recommendationConfidence: Double
    public var recommendationWindowDays: Int
    public var recurringGenerationHorizonDays: Int

    /// Whether the Kynora status item is shown in the menu bar.
    public var showsMenuBarExtra: Bool
    /// When true, closing the window leaves Kynora running in the menu bar
    /// instead of quitting — matching the menu-bar-companion pattern most
    /// background-friendly Mac apps use. When false, closing the last window
    /// behaves like an ordinary app and quits.
    public var keepsRunningWhenWindowClosed: Bool

    /// How many tasks may run at the same time (see `ConcurrencyPolicy`).
    public var maxRunningTasks: Int

    /// Show events from the user's calendars next to tasks. Off until the
    /// user connects a calendar.
    public var calendarSyncEnabled: Bool
    /// Calendars the user chose not to show (`CalendarInfo.id`).
    public var hiddenCalendarIDs: Set<String>

    /// Minutes before the working day starts that the planning reminder fires.
    public var planningLeadMinutes: Int
    /// Gap between repeats while the day is still unplanned.
    public var planningRepeatMinutes: Int
    /// How often the planning reminder repeats after the first one.
    public var planningMaxRepeats: Int
    /// Minutes before a scheduled start, for low and medium priority.
    public var startLeadMinutes: Int
    public var startLeadHighMinutes: Int
    public var startLeadCriticalMinutes: Int
    /// Nudge when a scheduled start passed and the task was not started.
    public var missedStartRemindersEnabled: Bool
    public var missedStartDelayMinutes: Int
    /// A second missed-start nudge this long after the first; 0 = none.
    public var missedStartRepeatMinutes: Int
    /// Nudge when a running task has used up its estimate.
    public var overEstimateRemindersEnabled: Bool
    public var overEstimateDelayMinutes: Int
    public var snoozeMinutes: Int
    /// Opened by macOS at login: stay in the menu bar, without a window.
    public var startsHiddenAtLogin: Bool
    /// Notify a few minutes before a meeting starts.
    public var meetingRemindersEnabled: Bool
    public var meetingLeadMinutes: Int
    /// One combined notification for events that appear, move or are cancelled.
    public var incomingEventsNotify: Bool
    /// How long changes are collected before that notification.
    public var incomingMergeMinutes: Int
    /// Nudge when a timer still runs after the working day (overtime included).
    public var leftRunningRemindersEnabled: Bool
    public var leftRunningDelayMinutes: Int
    /// Hold back reminders outside working hours; the bell still shows them.
    public var quietOutsideWorkingHours: Bool
    /// All reminders paused for a while.
    public var pause: ReminderPause?
    /// Opens Quick Add from any app; `nil` = off.
    public var quickAddHotKey: HotKey?
    /// Length of a focus session and the break after it.
    public var focusMinutes: Int
    public var focusBreakMinutes: Int
    /// Light, dark, or whatever macOS uses.
    public var appearance: AppearanceMode
    /// Automatic local backup.
    public var backup: BackupPreferences
    /// Extra copy in a cloud app's folder.
    public var cloudBackup = CloudBackupPreferences()
    /// Periodic screenshots of work in progress.
    public var screenshots = ScreenshotPreferences()

    /// Allowed range for `maxRunningTasks`.
    public static let runningTaskLimitRange = 1...5

    public init(
        workdayStartMinutes: Int = 9 * 60,
        workdayEndMinutes: Int = 17 * 60,
        defaultEstimateMinutes: Int = 30,
        maxCriticalTasksPerDay: Int = 3,
        maxHighPriorityTasksPerDay: Int = 5,
        workingWeekdays: Set<Weekday> = Weekday.workdays,
        notificationsEnabled: Bool = true,
        taskStartRemindersEnabled: Bool = true,
        deadlineRemindersEnabled: Bool = true,
        overdueRemindersEnabled: Bool = true,
        morningPlanningReminderEnabled: Bool = true,
        dailyReviewReminderEnabled: Bool = true,
        reviewLeadMinutes: Int = 0,
        deadlineLeadMinutes: Int = 30,
        recommendationMinimumOccurrences: Int = 3,
        recommendationConfidence: Double = 0.6,
        recommendationWindowDays: Int = 42,
        recurringGenerationHorizonDays: Int = 14,
        showsMenuBarExtra: Bool = true,
        keepsRunningWhenWindowClosed: Bool = true,
        maxRunningTasks: Int = ConcurrencyPolicy.maxRunningTasks,
        calendarSyncEnabled: Bool = false,
        hiddenCalendarIDs: Set<String> = [],
        planningLeadMinutes: Int = 0,
        planningRepeatMinutes: Int = 30,
        planningMaxRepeats: Int = 2,
        startLeadMinutes: Int = Priority.medium.startLeadMinutes,
        startLeadHighMinutes: Int = Priority.high.startLeadMinutes,
        startLeadCriticalMinutes: Int = Priority.critical.startLeadMinutes,
        missedStartRemindersEnabled: Bool = true,
        missedStartDelayMinutes: Int = 10,
        missedStartRepeatMinutes: Int = 30,
        overEstimateRemindersEnabled: Bool = true,
        overEstimateDelayMinutes: Int = 0,
        snoozeMinutes: Int = 10,
        startsHiddenAtLogin: Bool = true,
        meetingRemindersEnabled: Bool = true,
        meetingLeadMinutes: Int = 10,
        incomingEventsNotify: Bool = true,
        incomingMergeMinutes: Int = 5,
        leftRunningRemindersEnabled: Bool = true,
        leftRunningDelayMinutes: Int = 0,
        quietOutsideWorkingHours: Bool = false,
        pause: ReminderPause? = nil,
        quickAddHotKey: HotKey? = .quickAdd,
        focusMinutes: Int = 25,
        focusBreakMinutes: Int = 5,
        appearance: AppearanceMode = .system,
        backup: BackupPreferences = BackupPreferences()
    ) {
        self.workdayStartMinutes = workdayStartMinutes
        self.workdayEndMinutes = workdayEndMinutes
        self.defaultEstimateMinutes = defaultEstimateMinutes
        self.maxCriticalTasksPerDay = maxCriticalTasksPerDay
        self.maxHighPriorityTasksPerDay = maxHighPriorityTasksPerDay
        self.workingWeekdays = workingWeekdays
        self.notificationsEnabled = notificationsEnabled
        self.taskStartRemindersEnabled = taskStartRemindersEnabled
        self.deadlineRemindersEnabled = deadlineRemindersEnabled
        self.overdueRemindersEnabled = overdueRemindersEnabled
        self.morningPlanningReminderEnabled = morningPlanningReminderEnabled
        self.dailyReviewReminderEnabled = dailyReviewReminderEnabled
        self.reviewLeadMinutes = reviewLeadMinutes
        self.deadlineLeadMinutes = deadlineLeadMinutes
        self.recommendationMinimumOccurrences = recommendationMinimumOccurrences
        self.recommendationConfidence = recommendationConfidence
        self.recommendationWindowDays = recommendationWindowDays
        self.recurringGenerationHorizonDays = recurringGenerationHorizonDays
        self.showsMenuBarExtra = showsMenuBarExtra
        self.keepsRunningWhenWindowClosed = keepsRunningWhenWindowClosed
        self.maxRunningTasks = maxRunningTasks
        self.calendarSyncEnabled = calendarSyncEnabled
        self.hiddenCalendarIDs = hiddenCalendarIDs
        self.planningLeadMinutes = planningLeadMinutes
        self.planningRepeatMinutes = planningRepeatMinutes
        self.planningMaxRepeats = planningMaxRepeats
        self.startLeadMinutes = startLeadMinutes
        self.startLeadHighMinutes = startLeadHighMinutes
        self.startLeadCriticalMinutes = startLeadCriticalMinutes
        self.missedStartRemindersEnabled = missedStartRemindersEnabled
        self.missedStartDelayMinutes = missedStartDelayMinutes
        self.missedStartRepeatMinutes = missedStartRepeatMinutes
        self.overEstimateRemindersEnabled = overEstimateRemindersEnabled
        self.overEstimateDelayMinutes = overEstimateDelayMinutes
        self.snoozeMinutes = snoozeMinutes
        self.startsHiddenAtLogin = startsHiddenAtLogin
        self.meetingRemindersEnabled = meetingRemindersEnabled
        self.meetingLeadMinutes = meetingLeadMinutes
        self.incomingEventsNotify = incomingEventsNotify
        self.incomingMergeMinutes = incomingMergeMinutes
        self.leftRunningRemindersEnabled = leftRunningRemindersEnabled
        self.leftRunningDelayMinutes = leftRunningDelayMinutes
        self.quietOutsideWorkingHours = quietOutsideWorkingHours
        self.pause = pause
        self.quickAddHotKey = quickAddHotKey
        self.focusMinutes = focusMinutes
        self.focusBreakMinutes = focusBreakMinutes
        self.appearance = appearance
        self.backup = backup
    }

    // MARK: - Coding

    /// Decodes key by key, falling back to the default for anything missing.
    /// Settings saved by an older version (before a preference existed) must
    /// keep every value the user did set — synthesized `Codable` would fail
    /// on the first missing key and the store would reset *all* of them.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AppSettings.default
        self = fallback
        workdayStartMinutes = try container.decodeIfPresent(Int.self, forKey: .workdayStartMinutes) ?? fallback.workdayStartMinutes
        workdayEndMinutes = try container.decodeIfPresent(Int.self, forKey: .workdayEndMinutes) ?? fallback.workdayEndMinutes
        defaultEstimateMinutes = try container.decodeIfPresent(Int.self, forKey: .defaultEstimateMinutes) ?? fallback.defaultEstimateMinutes
        maxCriticalTasksPerDay = try container.decodeIfPresent(Int.self, forKey: .maxCriticalTasksPerDay) ?? fallback.maxCriticalTasksPerDay
        maxHighPriorityTasksPerDay = try container.decodeIfPresent(Int.self, forKey: .maxHighPriorityTasksPerDay) ?? fallback.maxHighPriorityTasksPerDay
        workingWeekdays = try container.decodeIfPresent(Set<Weekday>.self, forKey: .workingWeekdays) ?? fallback.workingWeekdays
        notificationsEnabled = try container.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? fallback.notificationsEnabled
        taskStartRemindersEnabled = try container.decodeIfPresent(Bool.self, forKey: .taskStartRemindersEnabled) ?? fallback.taskStartRemindersEnabled
        deadlineRemindersEnabled = try container.decodeIfPresent(Bool.self, forKey: .deadlineRemindersEnabled) ?? fallback.deadlineRemindersEnabled
        overdueRemindersEnabled = try container.decodeIfPresent(Bool.self, forKey: .overdueRemindersEnabled) ?? fallback.overdueRemindersEnabled
        morningPlanningReminderEnabled = try container.decodeIfPresent(Bool.self, forKey: .morningPlanningReminderEnabled) ?? fallback.morningPlanningReminderEnabled
        dailyReviewReminderEnabled = try container.decodeIfPresent(Bool.self, forKey: .dailyReviewReminderEnabled) ?? fallback.dailyReviewReminderEnabled
        if let lead = try container.decodeIfPresent(Int.self, forKey: .reviewLeadMinutes) {
            reviewLeadMinutes = lead
        } else if let fixed = try decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(Int.self, forKey: .dailyReviewMinutes) {
            // Older versions stored a time of day; keep its distance to the end.
            reviewLeadMinutes = max(0, workdayEndMinutes - fixed)
        }
        deadlineLeadMinutes = try container.decodeIfPresent(Int.self, forKey: .deadlineLeadMinutes) ?? fallback.deadlineLeadMinutes
        recommendationMinimumOccurrences = try container.decodeIfPresent(Int.self, forKey: .recommendationMinimumOccurrences) ?? fallback.recommendationMinimumOccurrences
        recommendationConfidence = try container.decodeIfPresent(Double.self, forKey: .recommendationConfidence) ?? fallback.recommendationConfidence
        recommendationWindowDays = try container.decodeIfPresent(Int.self, forKey: .recommendationWindowDays) ?? fallback.recommendationWindowDays
        recurringGenerationHorizonDays = try container.decodeIfPresent(Int.self, forKey: .recurringGenerationHorizonDays) ?? fallback.recurringGenerationHorizonDays
        showsMenuBarExtra = try container.decodeIfPresent(Bool.self, forKey: .showsMenuBarExtra) ?? fallback.showsMenuBarExtra
        keepsRunningWhenWindowClosed = try container.decodeIfPresent(Bool.self, forKey: .keepsRunningWhenWindowClosed) ?? fallback.keepsRunningWhenWindowClosed
        maxRunningTasks = try container.decodeIfPresent(Int.self, forKey: .maxRunningTasks) ?? fallback.maxRunningTasks
        calendarSyncEnabled = try container.decodeIfPresent(Bool.self, forKey: .calendarSyncEnabled) ?? fallback.calendarSyncEnabled
        hiddenCalendarIDs = try container.decodeIfPresent(Set<String>.self, forKey: .hiddenCalendarIDs) ?? fallback.hiddenCalendarIDs
        planningLeadMinutes = try container.decodeIfPresent(Int.self, forKey: .planningLeadMinutes) ?? fallback.planningLeadMinutes
        planningRepeatMinutes = try container.decodeIfPresent(Int.self, forKey: .planningRepeatMinutes) ?? fallback.planningRepeatMinutes
        planningMaxRepeats = try container.decodeIfPresent(Int.self, forKey: .planningMaxRepeats) ?? fallback.planningMaxRepeats
        startLeadMinutes = try container.decodeIfPresent(Int.self, forKey: .startLeadMinutes) ?? fallback.startLeadMinutes
        startLeadHighMinutes = try container.decodeIfPresent(Int.self, forKey: .startLeadHighMinutes) ?? fallback.startLeadHighMinutes
        startLeadCriticalMinutes = try container.decodeIfPresent(Int.self, forKey: .startLeadCriticalMinutes) ?? fallback.startLeadCriticalMinutes
        missedStartRemindersEnabled = try container.decodeIfPresent(Bool.self, forKey: .missedStartRemindersEnabled) ?? fallback.missedStartRemindersEnabled
        missedStartDelayMinutes = try container.decodeIfPresent(Int.self, forKey: .missedStartDelayMinutes) ?? fallback.missedStartDelayMinutes
        missedStartRepeatMinutes = try container.decodeIfPresent(Int.self, forKey: .missedStartRepeatMinutes) ?? fallback.missedStartRepeatMinutes
        overEstimateRemindersEnabled = try container.decodeIfPresent(Bool.self, forKey: .overEstimateRemindersEnabled) ?? fallback.overEstimateRemindersEnabled
        overEstimateDelayMinutes = try container.decodeIfPresent(Int.self, forKey: .overEstimateDelayMinutes) ?? fallback.overEstimateDelayMinutes
        snoozeMinutes = try container.decodeIfPresent(Int.self, forKey: .snoozeMinutes) ?? fallback.snoozeMinutes
        startsHiddenAtLogin = try container.decodeIfPresent(Bool.self, forKey: .startsHiddenAtLogin) ?? fallback.startsHiddenAtLogin
        meetingRemindersEnabled = try container.decodeIfPresent(Bool.self, forKey: .meetingRemindersEnabled) ?? fallback.meetingRemindersEnabled
        meetingLeadMinutes = try container.decodeIfPresent(Int.self, forKey: .meetingLeadMinutes) ?? fallback.meetingLeadMinutes
        incomingEventsNotify = try container.decodeIfPresent(Bool.self, forKey: .incomingEventsNotify) ?? fallback.incomingEventsNotify
        incomingMergeMinutes = try container.decodeIfPresent(Int.self, forKey: .incomingMergeMinutes) ?? fallback.incomingMergeMinutes
        leftRunningRemindersEnabled = try container.decodeIfPresent(Bool.self, forKey: .leftRunningRemindersEnabled) ?? fallback.leftRunningRemindersEnabled
        leftRunningDelayMinutes = try container.decodeIfPresent(Int.self, forKey: .leftRunningDelayMinutes) ?? fallback.leftRunningDelayMinutes
        quietOutsideWorkingHours = try container.decodeIfPresent(Bool.self, forKey: .quietOutsideWorkingHours) ?? fallback.quietOutsideWorkingHours
        pause = try container.decodeIfPresent(ReminderPause.self, forKey: .pause)
        // `null` means the user turned it off; only a missing key is the default.
        if container.contains(.quickAddHotKey) { quickAddHotKey = try container.decodeIfPresent(HotKey.self, forKey: .quickAddHotKey) }
        focusMinutes = try container.decodeIfPresent(Int.self, forKey: .focusMinutes) ?? fallback.focusMinutes
        focusBreakMinutes = try container.decodeIfPresent(Int.self, forKey: .focusBreakMinutes) ?? fallback.focusBreakMinutes
        appearance = try container.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? fallback.appearance
        backup = try container.decodeIfPresent(BackupPreferences.self, forKey: .backup) ?? fallback.backup
        cloudBackup = try container.decodeIfPresent(CloudBackupPreferences.self, forKey: .cloudBackup) ?? fallback.cloudBackup
        screenshots = try container.decodeIfPresent(ScreenshotPreferences.self, forKey: .screenshots) ?? fallback.screenshots
    }

    /// Written by hand for one reason: an absent shortcut must be saved as
    /// `null`, or it would come back as the default.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(workdayStartMinutes, forKey: .workdayStartMinutes)
        try container.encode(workdayEndMinutes, forKey: .workdayEndMinutes)
        try container.encode(defaultEstimateMinutes, forKey: .defaultEstimateMinutes)
        try container.encode(maxCriticalTasksPerDay, forKey: .maxCriticalTasksPerDay)
        try container.encode(maxHighPriorityTasksPerDay, forKey: .maxHighPriorityTasksPerDay)
        try container.encode(workingWeekdays, forKey: .workingWeekdays)
        try container.encode(notificationsEnabled, forKey: .notificationsEnabled)
        try container.encode(taskStartRemindersEnabled, forKey: .taskStartRemindersEnabled)
        try container.encode(deadlineRemindersEnabled, forKey: .deadlineRemindersEnabled)
        try container.encode(overdueRemindersEnabled, forKey: .overdueRemindersEnabled)
        try container.encode(morningPlanningReminderEnabled, forKey: .morningPlanningReminderEnabled)
        try container.encode(dailyReviewReminderEnabled, forKey: .dailyReviewReminderEnabled)
        try container.encode(reviewLeadMinutes, forKey: .reviewLeadMinutes)
        try container.encode(deadlineLeadMinutes, forKey: .deadlineLeadMinutes)
        try container.encode(recommendationMinimumOccurrences, forKey: .recommendationMinimumOccurrences)
        try container.encode(recommendationConfidence, forKey: .recommendationConfidence)
        try container.encode(recommendationWindowDays, forKey: .recommendationWindowDays)
        try container.encode(recurringGenerationHorizonDays, forKey: .recurringGenerationHorizonDays)
        try container.encode(showsMenuBarExtra, forKey: .showsMenuBarExtra)
        try container.encode(keepsRunningWhenWindowClosed, forKey: .keepsRunningWhenWindowClosed)
        try container.encode(maxRunningTasks, forKey: .maxRunningTasks)
        try container.encode(calendarSyncEnabled, forKey: .calendarSyncEnabled)
        try container.encode(hiddenCalendarIDs, forKey: .hiddenCalendarIDs)
        try container.encode(planningLeadMinutes, forKey: .planningLeadMinutes)
        try container.encode(planningRepeatMinutes, forKey: .planningRepeatMinutes)
        try container.encode(planningMaxRepeats, forKey: .planningMaxRepeats)
        try container.encode(startLeadMinutes, forKey: .startLeadMinutes)
        try container.encode(startLeadHighMinutes, forKey: .startLeadHighMinutes)
        try container.encode(startLeadCriticalMinutes, forKey: .startLeadCriticalMinutes)
        try container.encode(missedStartRemindersEnabled, forKey: .missedStartRemindersEnabled)
        try container.encode(missedStartDelayMinutes, forKey: .missedStartDelayMinutes)
        try container.encode(missedStartRepeatMinutes, forKey: .missedStartRepeatMinutes)
        try container.encode(overEstimateRemindersEnabled, forKey: .overEstimateRemindersEnabled)
        try container.encode(overEstimateDelayMinutes, forKey: .overEstimateDelayMinutes)
        try container.encode(snoozeMinutes, forKey: .snoozeMinutes)
        try container.encode(startsHiddenAtLogin, forKey: .startsHiddenAtLogin)
        try container.encode(meetingRemindersEnabled, forKey: .meetingRemindersEnabled)
        try container.encode(meetingLeadMinutes, forKey: .meetingLeadMinutes)
        try container.encode(incomingEventsNotify, forKey: .incomingEventsNotify)
        try container.encode(incomingMergeMinutes, forKey: .incomingMergeMinutes)
        try container.encode(leftRunningRemindersEnabled, forKey: .leftRunningRemindersEnabled)
        try container.encode(leftRunningDelayMinutes, forKey: .leftRunningDelayMinutes)
        try container.encode(quietOutsideWorkingHours, forKey: .quietOutsideWorkingHours)
        try container.encodeIfPresent(pause, forKey: .pause)
        try container.encode(quickAddHotKey, forKey: .quickAddHotKey)
        try container.encode(focusMinutes, forKey: .focusMinutes)
        try container.encode(focusBreakMinutes, forKey: .focusBreakMinutes)
        try container.encode(appearance, forKey: .appearance)
        try container.encode(backup, forKey: .backup)
        try container.encode(cloudBackup, forKey: .cloudBackup)
        try container.encode(screenshots, forKey: .screenshots)
    }

    private enum LegacyKeys: String, CodingKey { case dailyReviewMinutes }

    private enum CodingKeys: String, CodingKey {
        case workdayStartMinutes, workdayEndMinutes, defaultEstimateMinutes, maxCriticalTasksPerDay, maxHighPriorityTasksPerDay, workingWeekdays, notificationsEnabled, taskStartRemindersEnabled, deadlineRemindersEnabled, overdueRemindersEnabled, morningPlanningReminderEnabled, dailyReviewReminderEnabled, deadlineLeadMinutes, recommendationMinimumOccurrences, recommendationConfidence, recommendationWindowDays, recurringGenerationHorizonDays, showsMenuBarExtra, keepsRunningWhenWindowClosed, maxRunningTasks, calendarSyncEnabled, hiddenCalendarIDs
        case planningLeadMinutes, planningRepeatMinutes, planningMaxRepeats, startLeadMinutes, startLeadHighMinutes, startLeadCriticalMinutes, missedStartRemindersEnabled, missedStartDelayMinutes, missedStartRepeatMinutes, overEstimateRemindersEnabled, overEstimateDelayMinutes, snoozeMinutes, startsHiddenAtLogin, backup
        case reviewLeadMinutes, meetingRemindersEnabled, meetingLeadMinutes, incomingEventsNotify, incomingMergeMinutes, leftRunningRemindersEnabled, leftRunningDelayMinutes, quietOutsideWorkingHours, pause, quickAddHotKey, focusMinutes, focusBreakMinutes, appearance, cloudBackup, screenshots
    }

    public static let `default` = AppSettings()

    /// Daily capacity in minutes, derived from the configured working hours.
    public var dailyCapacityMinutes: Int {
        max(0, workdayEndMinutes - workdayStartMinutes)
    }

    /// Lead before a scheduled start, by priority.
    public func startLeadMinutes(for priority: Priority) -> Int {
        switch priority {
        case .low, .medium: startLeadMinutes
        case .high: startLeadHighMinutes
        case .critical: startLeadCriticalMinutes
        }
    }

    public func isWorkingDay(_ day: EpochDay, calendar: Calendar) -> Bool {
        let date = calendar.date(from: day)
        let weekdayNumber = calendar.component(.weekday, from: date)
        guard let weekday = Weekday(rawValue: weekdayNumber) else { return true }
        return workingWeekdays.contains(weekday)
    }
}

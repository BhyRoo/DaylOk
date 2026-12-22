import Foundation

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
    public var morningPlanningMinutes: Int
    public var dailyReviewReminderEnabled: Bool
    public var dailyReviewMinutes: Int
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
        morningPlanningMinutes: Int = 8 * 60 + 30,
        dailyReviewReminderEnabled: Bool = true,
        dailyReviewMinutes: Int = 17 * 60,
        deadlineLeadMinutes: Int = 30,
        recommendationMinimumOccurrences: Int = 3,
        recommendationConfidence: Double = 0.6,
        recommendationWindowDays: Int = 42,
        recurringGenerationHorizonDays: Int = 14,
        showsMenuBarExtra: Bool = true,
        keepsRunningWhenWindowClosed: Bool = true,
        maxRunningTasks: Int = ConcurrencyPolicy.maxRunningTasks,
        calendarSyncEnabled: Bool = false,
        hiddenCalendarIDs: Set<String> = []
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
        self.morningPlanningMinutes = morningPlanningMinutes
        self.dailyReviewReminderEnabled = dailyReviewReminderEnabled
        self.dailyReviewMinutes = dailyReviewMinutes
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
        morningPlanningMinutes = try container.decodeIfPresent(Int.self, forKey: .morningPlanningMinutes) ?? fallback.morningPlanningMinutes
        dailyReviewReminderEnabled = try container.decodeIfPresent(Bool.self, forKey: .dailyReviewReminderEnabled) ?? fallback.dailyReviewReminderEnabled
        dailyReviewMinutes = try container.decodeIfPresent(Int.self, forKey: .dailyReviewMinutes) ?? fallback.dailyReviewMinutes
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
    }

    private enum CodingKeys: String, CodingKey {
        case workdayStartMinutes, workdayEndMinutes, defaultEstimateMinutes, maxCriticalTasksPerDay, maxHighPriorityTasksPerDay, workingWeekdays, notificationsEnabled, taskStartRemindersEnabled, deadlineRemindersEnabled, overdueRemindersEnabled, morningPlanningReminderEnabled, morningPlanningMinutes, dailyReviewReminderEnabled, dailyReviewMinutes, deadlineLeadMinutes, recommendationMinimumOccurrences, recommendationConfidence, recommendationWindowDays, recurringGenerationHorizonDays, showsMenuBarExtra, keepsRunningWhenWindowClosed, maxRunningTasks, calendarSyncEnabled, hiddenCalendarIDs
    }

    public static let `default` = AppSettings()

    /// Daily capacity in minutes, derived from the configured working hours.
    public var dailyCapacityMinutes: Int {
        max(0, workdayEndMinutes - workdayStartMinutes)
    }

    public func isWorkingDay(_ day: EpochDay, calendar: Calendar) -> Bool {
        let date = calendar.date(from: day)
        let weekdayNumber = calendar.component(.weekday, from: date)
        guard let weekday = Weekday(rawValue: weekdayNumber) else { return true }
        return workingWeekdays.contains(weekday)
    }
}

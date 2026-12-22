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

    /// Whether the DaylOk status item is shown in the menu bar.
    public var showsMenuBarExtra: Bool
    /// When true, closing the window leaves DaylOk running in the menu bar
    /// instead of quitting — matching the menu-bar-companion pattern most
    /// background-friendly Mac apps use. When false, closing the last window
    /// behaves like an ordinary app and quits.
    public var keepsRunningWhenWindowClosed: Bool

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
        keepsRunningWhenWindowClosed: Bool = true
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

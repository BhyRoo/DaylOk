import Foundation

/// The user's commitment for one day. Plan items are a lightweight ordering on
/// top of tasks; the tasks themselves remain the source of truth.
public struct DailyPlan: Hashable, Codable, Sendable {
    public var day: EpochDay
    public var capacityMinutes: Int
    public var confirmedAt: Date?
    public var reviewedAt: Date?
    public var summary: String
    public var blockers: String
    /// This day's own hours; `nil` follows the settings. Optional so older
    /// archives without them still decode.
    public var workdayStartMinutes: Int?
    public var workdayEndMinutes: Int?
    public var overtimeMinutes: Int?

    public init(
        day: EpochDay,
        capacityMinutes: Int,
        confirmedAt: Date? = nil,
        reviewedAt: Date? = nil,
        summary: String = "",
        blockers: String = "",
        workdayStartMinutes: Int? = nil,
        workdayEndMinutes: Int? = nil,
        overtimeMinutes: Int? = nil
    ) {
        self.day = day
        self.capacityMinutes = capacityMinutes
        self.confirmedAt = confirmedAt
        self.reviewedAt = reviewedAt
        self.summary = summary
        self.blockers = blockers
        self.workdayStartMinutes = workdayStartMinutes
        self.workdayEndMinutes = workdayEndMinutes
        self.overtimeMinutes = overtimeMinutes
    }

    public var isConfirmed: Bool { confirmedAt != nil }

    /// Whether this day's hours differ from the settings.
    public var hasCustomHours: Bool {
        workdayStartMinutes != nil || workdayEndMinutes != nil || (overtimeMinutes ?? 0) > 0
    }

    /// This day's working hours, falling back to `settings` for anything not set.
    public func workingHours(settings: AppSettings) -> WorkingHours {
        WorkingHours(
            startMinutes: workdayStartMinutes ?? settings.workdayStartMinutes,
            endMinutes: workdayEndMinutes ?? settings.workdayEndMinutes,
            overtimeMinutes: overtimeMinutes ?? 0
        )
    }

    /// Sets this day's hours (`nil` = back to the settings) and keeps the
    /// capacity in step with them.
    public mutating func setWorkingHours(_ hours: WorkingHours?, settings: AppSettings) {
        workdayStartMinutes = hours?.startMinutes
        workdayEndMinutes = hours?.endMinutes
        overtimeMinutes = hours.map(\.overtimeMinutes).flatMap { $0 > 0 ? $0 : nil }
        capacityMinutes = (hours ?? WorkingHours(settings: settings)).capacityMinutes
    }
}

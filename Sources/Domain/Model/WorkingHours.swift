import Foundation

/// One day's working hours, in minutes from midnight: when it starts, when it
/// normally ends, and how much overtime is allowed on top.
///
/// The defaults come from `AppSettings`; a `DailyPlan` can move them for its
/// own day (starting late shifts the whole day, e.g. 10:00–19:00) and allow up
/// to `maxOvertimeMinutes` of overtime.
public struct WorkingHours: Hashable, Codable, Sendable {
    /// Overtime is capped: a plan may stretch the day, not double it.
    public static let maxOvertimeMinutes = 120

    public var startMinutes: Int
    public var endMinutes: Int
    public var overtimeMinutes: Int

    public init(startMinutes: Int, endMinutes: Int, overtimeMinutes: Int = 0) {
        let start = min(max(0, startMinutes), 23 * 60)
        self.startMinutes = start
        self.endMinutes = min(max(endMinutes, start + 15), 24 * 60)
        self.overtimeMinutes = min(max(0, overtimeMinutes), Self.maxOvertimeMinutes)
    }

    /// The configured default day, without overtime.
    public init(settings: AppSettings) {
        self.init(startMinutes: settings.workdayStartMinutes, endMinutes: settings.workdayEndMinutes)
    }

    /// The end including overtime, never past midnight.
    public var latestEndMinutes: Int { min(24 * 60, endMinutes + overtimeMinutes) }

    /// The whole working window, overtime included.
    public var window: Range<Int> { startMinutes..<max(latestEndMinutes, startMinutes + 15) }

    /// Working time available, overtime included.
    public var capacityMinutes: Int { max(0, latestEndMinutes - startMinutes) }

    /// The same day moved to start at `minutes`, keeping its length.
    public func shifted(toStart minutes: Int) -> WorkingHours {
        WorkingHours(
            startMinutes: minutes,
            endMinutes: minutes + (endMinutes - startMinutes),
            overtimeMinutes: overtimeMinutes
        )
    }
}
